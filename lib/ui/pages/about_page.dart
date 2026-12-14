import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/app_config.dart';
import '../../services/media_service.dart';
import '../widgets/page_bg.dart';
import 'update_helper.dart';

/// 关于：版本 / 检查更新 / 媒体通知状态 / 简介。作为设置页一级入口。
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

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
          '关于',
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
          MiuixSmallTitle('关于'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${AppConfig.appName} ${AppConfig.versionName}',
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: () => checkAppUpdate(context),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Text(
                              '检查更新',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ValueListenableBuilder<bool>(
                      valueListenable: MediaService.ready,
                      builder: (context, mediaReady, _) {
                        return Row(
                          children: [
                            Icon(
                              mediaReady
                                  ? Icons.notifications_active_rounded
                                  : Icons.notifications_off_rounded,
                              size: 15,
                              color: mediaReady
                                  ? const Color(0xFF31C27C)
                                  : colors.onSurfaceVariantSummary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              mediaReady ? '媒体通知已启用' : '媒体通知未启用',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        );
                      },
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
