import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/app_config.dart';
import '../../core/guazi_tone.dart';
import '../../platform/app_form.dart';
import '../../services/account_service.dart';
import '../../services/license_service.dart';
import '../../services/play_history.dart';
import '../widgets/cyshine.dart';
import '../widgets/page_bg.dart';
import '../widgets/member_badge.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'community_page.dart';
import 'appearance_page.dart';
import 'download_page.dart';
import 'lyric_settings_page.dart';
import 'more_settings_page.dart';
import 'backup_source_page.dart';
import 'play_settings_page.dart';
import 'play_history_page.dart';
import 'plugins_page.dart';
import 'scan_settings_page.dart';

/// 设置页：分三组入口（播放与歌词 / 外观与数据 / 其他），
/// 每项独立渐变色图标块，卡片式列表。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  /// 长按「关于」的时间戳：长按抬起时内层卡片仍可能补发一次点击，
  /// 这里做一次防抖，避免同时推开两个页面（表现为明显卡顿）。
  static DateTime _lastLongPress = DateTime.fromMillisecondsSinceEpoch(0);

  /// 账号入口：未登录时是「注册账号」，登录后直接显示 QQ 头像、
  /// 昵称、陪伴天数与邮箱验证状态。
  Widget _accountEntry(BuildContext context) {
    return AnimatedBuilder(
      animation: AccountService.instance,
      builder: (context, _) {
        final a = AccountService.instance;
        final colors = MiuixTheme.of(context).colors;
        final dark = Theme.of(context).brightness == Brightness.dark;
        final logged = a.loggedIn;
        final avatar = a.avatarUrl;
        final title = logged
            ? (a.nick.isEmpty ? '我的账号' : a.nick)
            : '注册 / 登录账号';
        final subtitle = logged
            ? '陪伴 ${a.companionDays} 天 · ${a.email} · 邮箱已绑定'
            : '注册账号 · 绑定 QQ 邮箱';
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
          child: CsCard(
            radius: Cs.rBig,
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AccountPage()),
            ),
            child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    clipBehavior: Clip.antiAlias,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(21),
                      gradient: logged
                          ? null
                          : const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFF3B7BFF), Color(0xFF7C6CFF)],
                            ),
                      color: logged
                          ? (dark
                              ? GuaziTone.darkContainer
                              : GuaziTone.lightContainer)
                          : null,
                    ),
                    child: logged
                        ? (avatar == null
                            ? Icon(Icons.person_rounded,
                                size: 22,
                                color: colors.onSurfaceVariantSummary)
                            : Image.network(
                                avatar,
                                width: 42,
                                height: 42,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Icon(
                                  Icons.person_rounded,
                                  size: 22,
                                  color: colors.onSurfaceVariantSummary,
                                ),
                              ))
                        : const Icon(Icons.person_rounded,
                            size: 22, color: Colors.white),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onSurface,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.1,
                                ),
                              ),
                            ),
                            if (LicenseService.instance.member) ...[
                              const SizedBox(width: 6),
                              MemberBadge(
                                tier: LicenseService.instance.tier,
                                compact: true,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 11.5,
                            height: 1.25,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 21,
                    color:
                        colors.onSurfaceVariantActions.withValues(alpha: 0.7),
                  ),
                ],
              ),
          ),
        );
      },
    );
  }

  /// 设置页所有功能入口统一使用同一个色块（深蓝线描图标 + 淡蓝底）。
  static const Color _kEntryTint = Color(0xFF2E4C79);

  // 免激活版本：不显示「永久会员」身份字样，统一用中性状态。
  static String _tierLabel(String tier) => '已开通';

  Widget _entry(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Color tint,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    final colors = MiuixTheme.of(context).colors;
    final accent = Cs.accent(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: CsCard(
        radius: Cs.rCard,
        padding: const EdgeInsets.fromLTRB(13, 12, 14, 12),
        onTap: () {
          // 长按刚触发过：忽略这次抬起补发的点击
          if (DateTime.now().difference(_lastLongPress) <
              const Duration(milliseconds: 700)) {
            return;
          }
          onTap();
        },
        onLongPress: onLongPress == null
            ? null
            : () {
                _lastLongPress = DateTime.now();
                HapticFeedback.mediumImpact();
                onLongPress();
              },
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    accent.withValues(alpha: 0.24),
                    accent.withValues(alpha: 0.08),
                  ],
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: accent.withValues(alpha: 0.24),
                  width: 1,
                ),
              ),
              child: Icon(icon, size: 21, color: accent),
            ),
            const SizedBox(width: 13),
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
                      letterSpacing: 0.1,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 21,
              color: colors.onSurfaceVariantActions.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }

  /// 分组标题（配合 CyShine 玻璃卡片分组的顶部小标题）。
  Widget _groupTitle(String title, String sub) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: CsSectionTitle(title, sub: sub),
    );
  }

  @override
  Widget build(BuildContext context) {
    final phone = DeviceForm.current == AppForm.phone;
    return ListenableBuilder(
      listenable: LicenseService.instance,
      builder: (context, _) {
        final premium = LicenseService.instance.premium;
        final list = ListView(
        // 设置项很多且每项都带卡片描边：预构建 1400，避免快速滑动时
        // 边滑边建、边建边画阴影（这是设置页上下滑「一顿一顿」的来源）。
        cacheExtent: 500,
        // 内容不足一屏时也允许拖动（之前「往下滑滑不动」就是这么来的）
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        // 底部只给悬浮导航留出刚好够用的高度：之前固定 140，
        // 滑到底会空出一大片白，看着像页面没画完。
        padding: EdgeInsets.only(
          top: MediaQuery.paddingOf(context).top + 6,
          bottom: MediaQuery.paddingOf(context).bottom + 98,
        ),
        children: [
          _accountEntry(context),
          _groupTitle('音乐库与数据', 'LIBRARY & DATA'),
          // 听歌榜单 / 听歌排行榜已按需求移除入口（数据仍在本地，不影响使用）。
          _entry(
            context,
            icon: Icons.groups_rounded,
            title: '社区',
            subtitle: '加群交流 · 群号 ${AppConfig.groupNo} · 赞助支持',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const CommunityPage())),
          ),
          if (premium)
            AnimatedBuilder(
              animation: PlayHistory.instance,
              builder: (context, _) {
                final hist = PlayHistory.instance;
                final sub = hist.isEmpty
                    ? '重温最近听过的歌曲 · 随机 / 顺序一键切换'
                    : '一共听过 ${hist.totalSongs} 首 · 累计播放 ${hist.totalPlays} 次';
                return _entry(
                  context,
                  icon: Icons.history_rounded,
                  title: '播放历史',
                  subtitle: sub,
                  tint: _kEntryTint,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const PlayHistoryPage()),
                  ),
                );
              },
            ),
          // 插件管理挪到播放设置上方（音源配置与播放强相关，放在一起更好找）。
          _groupTitle('播放与音源', 'PLAYBACK & SOURCE'),
          _entry(
            context,
            icon: Icons.extension_rounded,
            title: '插件管理',
            subtitle: '音源配置管理 / 音源检测',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const PluginsPage())),
          ),
          _entry(
            context,
            icon: Icons.play_circle_outline_rounded,
            title: '播放设置',
            subtitle: premium
                ? '音质设置 / 记忆播放 / 自动跳过 / 音频输出'
                : '音质设置 / 记忆播放 / 自动跳过',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const PlaySettingsPage())),
          ),
          _entry(
            context,
            icon: Icons.lyrics_outlined,
            title: '歌词设置',
            subtitle: premium
                ? '歌词字号 / TTML 逐字歌词 / 歌词状态栏'
                : '歌词字号 / TTML 逐字歌词',
            tint: _kEntryTint,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const LyricSettingsPage()),
            ),
          ),
          // 下载：任意卡密激活后可用（含普通卡），仅未激活不展示入口。
          if (LicenseService.instance.canDownload)
            _entry(
              context,
              icon: Icons.download_rounded,
              title: '下载管理',
              subtitle: '保存文件夹 / 各平台下载音质 / 已下载歌曲',
              tint: _kEntryTint,
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const DownloadPage())),
            ),
          _entry(
            context,
            icon: Icons.library_music_outlined,
            title: '扫描设置',
            subtitle: '所有文件访问 / 选择文件夹扫描 / 重扫媒体库',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const ScanSettingsPage())),
          ),
          _groupTitle('应用与系统', 'APP & SYSTEM'),
          _entry(
            context,
            icon: Icons.palette_outlined,
            title: '外观与显示',
            subtitle: '主题模式 / 自定义壁纸',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const AppearancePage())),
          ),
          _entry(
            context,
            icon: Icons.more_horiz_rounded,
            title: '更多',
            subtitle: '缓存 / 数据备份 / 日志',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const MoreSettingsPage())),
          ),
          AnimatedBuilder(
            animation: LicenseService.instance,
            builder: (context, _) {
              final license = LicenseService.instance;
              // 「激活卡密」只在已激活后才出现：未激活用户看不到任何
              // 与卡密 / 会员相关的入口（激活走账号页 / 社区）。
              if (!license.premium) return const SizedBox.shrink();
              final code = license.code ?? '';
              final masked = code.length >= 4
                  ? '****${code.substring(code.length - 4)}'
                  : '';
              return _entry(
                context,
                icon: Icons.vpn_key_rounded,
                title: '激活卡密',
                subtitle: '已激活 $masked · 全部功能可用',
                tint: _kEntryTint,
                onTap: () {
                  if (license.premium) {
                    showDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('已激活'),
                        content: Text(
                          '本机已绑定卡密 $masked，全部功能可用。\n'
                          '换手机时点下面「解绑本机」即可，管理页会自动同步。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () async {
                              Navigator.of(dialogContext).pop();
                              final yes = await showDialog<bool>(
                                context: context,
                                builder: (c) => AlertDialog(
                                  title: const Text('解绑本机'),
                                  content: const Text(
                                    '解绑后这张卡密会与本机脱钩，可以拿去激活新设备；'
                                    '本机会回到未激活状态，需要重新输入卡密。',
                                    style: TextStyle(fontSize: 13, height: 1.6),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.of(c).pop(false),
                                      child: const Text('取消'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.of(c).pop(true),
                                      child: const Text('确认解绑'),
                                    ),
                                  ],
                                ),
                              );
                              if (yes != true) return;
                              final ok = await LicenseService.instance.unbind();
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? '已解绑本机，卡密可给新设备使用（管理页已同步）'
                                        : (LicenseService.instance.error ??
                                            '解绑失败，请稍后重试'),
                                  ),
                                ),
                              );
                            },
                            child: const Text('解绑本机'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.of(dialogContext).pop(),
                            child: const Text('知道了'),
                          ),
                        ],
                      ),
                    );
                    return;
                  }
                },
              );
            },
          ),
          _entry(
            context,
            icon: Icons.info_outline_rounded,
            title: '关于',
            subtitle: '版本 / 检查更新 / 媒体通知',
            tint: _kEntryTint,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const AboutPage())),
            onLongPress: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const BackupSourcePage())),
          ),
        ],
      );
        if (!phone) {
          return Container(color: settingsPageBackground(context), child: list);
        }
        // 手机形态：CyShine 玻璃卡片排布（渐变 + 强调色光晕背景铺底）。
        return Stack(
          fit: StackFit.expand,
          children: [
            const CsBackdrop(),
            RepaintBoundary(child: list),
          ],
        );
      },
    );
  }
}
