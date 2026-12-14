import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../models/platform_quality.dart';
import '../../models/quality_catalog.dart';
import '../../services/cache_service.dart';
import '../../services/license_service.dart';
import '../../services/lock_screen.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../../services/song_cache.dart';
import '../../services/media_service.dart';
import 'lyric_status_page.dart';
import 'quality_platform_page.dart';
import '../widgets/page_bg.dart';
import '../widgets/platform_icon.dart';
import '../widgets/section_header.dart';
import 'player_page.dart';

/// 播放设置：音质设置 / 播放记忆 / 播放行为 / 音频输出与声效入口。
class PlaySettingsPage extends StatelessWidget {
  const PlaySettingsPage({super.key});

  /// 一个平台一行：平台图标 + 名称 + 当前音质 + 右箭头，点进去选档位。
  Widget _platformQualityRow(
    BuildContext context, {
    required PlatformQualitySpec spec,
    required String current,
    required String detected,
  }) {
    final colors = MiuixTheme.of(context).colors;
    final playing = detected.split(':').last == spec.id;
    final platform = detectPlatform([spec.name, spec.id]);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).push(
        appleRoute(QualityPlatformPage(spec: spec)),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        decoration: BoxDecoration(
          color: playing
              ? colors.primary.withValues(alpha: 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            if (platform == MusicPlatform.unknown)
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: Color(0xFF111114),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.apple, size: 19, color: Colors.white),
              )
            else
              PlatformIcon(platform: platform, size: 34, showTile: false),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        spec.name,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (playing) ...[
                        const SizedBox(width: 6),
                        Text(
                          '正在播放',
                          style: TextStyle(
                            color: colors.primary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '当前 ${qualityLabelOf(current)} · 支持 ${spec.options.length} 档',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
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
    );
  }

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

  /// 入口行：图标 + 标题 + 副标题 + 右箭头。
  Widget _entryRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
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

  Future<void> _requestNotification(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final status = await Permission.notification.status;
      if (status.isGranted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('通知权限已授予，媒体通知可正常显示')),
        );
        return;
      }
      final result = await Permission.notification.request();
      if (result.isGranted) {
        messenger.showSnackBar(const SnackBar(content: Text('已授权，播放时会显示媒体通知')));
        return;
      }
      final after = await Permission.notification.status;
      if (after.isPermanentlyDenied) {
        await openAppSettings();
        messenger.showSnackBar(
          const SnackBar(content: Text('请在系统设置中允许栖音音乐发送通知')),
        );
      } else {
        messenger.showSnackBar(
          const SnackBar(content: Text('未授权，请到系统设置中开启通知权限')),
        );
      }
    } catch (e) {
      messenger.showSnackBar(const SnackBar(content: Text('当前平台不支持通知权限设置')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final player = context.watch<PlayerService>();
    final colors = MiuixTheme.of(context).colors;
    final premium = LicenseService.instance.premium;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '播放设置',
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
          SectionHeader('音质设置'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 14,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '音源平台音质 · 各平台分开选择，点进去看支持的档位',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    for (final spec in kPlatformQualities.map(
                      QualityCatalog.instance.specFor,
                    )) ...[
                      _platformQualityRow(
                        context,
                        spec: spec,
                        current: settings.qualityFor(spec.id),
                        detected: player.current?.source ?? '',
                      ),
                      const SizedBox(height: 6),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          SectionHeader('播放记忆'),
          _switchCard(
            context,
            title: '记忆播放',
            desc: '重新打开软件后，从上次播放的位置继续',
            value: settings.rememberPlay,
            onChanged: (value) {
              settings.setRememberPlay(value);
              context.read<PlayerService>().rememberPosition = value;
            },
          ),
          const SizedBox(height: 10),
          // 边听边存：在线播放时把音频缓存到本地，断网也能听。
          // 放在「记忆播放」正下方，缓存上限 / 仅 WiFi 两项在弹层里调。
          const _ListenSaveCard(),
          const SizedBox(height: 10),
          // 自动播放：紧贴「边听边存」下方（用户指定位置）。
          _switchCard(
            context,
            title: '自动播放',
            desc: '进入软件后自动播放上次的歌曲（默认开启）',
            value: settings.autoPlayOnLaunch,
            onChanged: (value) {
              settings.setAutoPlayOnLaunch(value);
            },
          ),
          const SizedBox(height: 14),
          SectionHeader('播放行为'),
          _switchCard(
            context,
            title: '无缝切换',
            desc:
                '气泡水Pro式无缝：单播放器换源不留静音空档，直链缓存命中即播，'
                '配合在线流缓冲调优让切歌更连贯（歌单自动切歌、手动切歌都生效）',
            value: settings.seamlessSwitch,
            onChanged: (value) {
              settings.setSeamlessSwitch(value);
              context.read<PlayerService>().seamlessSwitch = value;
            },
          ),
          const SizedBox(height: 10),
          if (premium) ...[
            const SizedBox(height: 10),
            _entryRow(
              context,
              icon: Icons.text_fields_rounded,
              title: '状态栏歌词（悬浮窗版）',
              subtitle: '开启 / 左右 / 上下 / 宽度 / 颜色',
              onTap: () => Navigator.of(
                context,
              ).push(appleRoute(const LyricStatusPage())),
            ),
          ],
          const SizedBox(height: 10),
          _switchCard(
            context,
            title: '不与其他应用一同播放',
            desc: '开启后不与其他应用抢占音频焦点',
            value: settings.shareAudio,
            onChanged: (value) =>
                context.read<SettingsStore>().setShareAudio(value),
          ),
          const SizedBox(height: 14),
          SectionHeader('音质与输出'),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              onPressed: () => _requestNotification(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.notifications_active_outlined,
                      size: 20,
                      color: colors.onSurfaceVariantSummary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '播放通知权限',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: MediaService.ready,
                      builder: (context, ready, _) => Text(
                        ready ? '已启用' : '授权',
                        style: TextStyle(
                          color: ready
                              ? const Color(0xFF31C27C)
                              : colors.primary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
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
          ),
        ],
      ),
    );
  }
}

/// 开启沉浸式锁屏后的底部通知：固定在屏幕下方，3 秒自动收起。
///
/// 用 floating SnackBar 而不是 toast：它跟随主题、支持点「去设置」跳系统权限页；
/// 带 action 的 SnackBar 在无障碍模式下不会自己消失，所以这里额外用一个
/// 3 秒定时器显式 close，保证任何机器上都是 3 秒后隐藏。
void _lockTip(BuildContext context) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  final tip = messenger.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 3),
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 22),
      elevation: 6,
      backgroundColor: const Color(0xF21C1C1E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      content: const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '沉浸式锁屏已开启',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          SizedBox(height: 3),
          Text(
            '播放中息屏即可看到；若没浮出，请允许「后台弹出界面 / 自启动」',
            style: TextStyle(fontSize: 12, color: Color(0xB3FFFFFF)),
          ),
        ],
      ),
      action: SnackBarAction(
        label: '去设置',
        textColor: const Color(0xFF7CC4FF),
        onPressed: () => LockScreen.instance.requestPermission(),
      ),
    ),
  );
  Future<void>.delayed(const Duration(seconds: 3), tip.close);
}

/// 「边听边存」卡片：开关 + 缓存上限 + 仅 WiFi 三个入口。
///
/// 走 [CacheService] 的偏好（不是 SettingsStore），因为真正写缓存的是
/// `SongCache`，两边必须读同一份 key，否则设置页显示开启、缓存却不写。
class _ListenSaveCard extends StatefulWidget {
  const _ListenSaveCard();

  @override
  State<_ListenSaveCard> createState() => _ListenSaveCardState();
}

class _ListenSaveCardState extends State<_ListenSaveCard> {
  bool _enabled = true;
  bool _wifiOnly = true;
  int _limitMb = 256;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final enabled = await CacheService.listenEnabled();
    final wifi = await CacheService.listenWifiOnly();
    final limit = await CacheService.songLimitMb();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _wifiOnly = wifi;
      _limitMb = limit;
      _loaded = true;
    });
  }

  String get _limitLabel =>
      _limitMb >= 1024 ? '${_limitMb ~/ 1024} GB' : '$_limitMb MB';

  Future<void> _toggle(bool value) async {
    await CacheService.setListenEnabled(value);
    if (!mounted) return;
    setState(() => _enabled = value);
  }

  Future<void> _openSheet() async {
    final colors = MiuixTheme.of(context).colors;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.cloud_download_outlined,
                      size: 19,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '边听边存',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Text(
                  '在线播放时把歌曲缓存到本机，没网络 / 飞行模式也能直接听；'
                  '缓存按上限自动淘汰最久未播放的歌曲。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                title: Text(
                  '缓存上限',
                  style: TextStyle(color: colors.onSurface, fontSize: 15),
                ),
                subtitle: Text(
                  '当前 $_limitLabel · 超出后自动清理旧缓存',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: colors.onSurfaceVariantActions,
                ),
                onTap: () async {
                  const options = <int>[256, 512, 1024, 2048];
                  final picked = await _pickLimit(ctx, options);
                  if (picked == null) return;
                  await CacheService.setSongLimitMb(picked);
                  await SongCache.instance.sweep();
                  if (!mounted) return;
                  setState(() => _limitMb = picked);
                  setSheet(() {});
                },
              ),
              SwitchListTile(
                title: Text(
                  '仅 WiFi 下自动缓存',
                  style: TextStyle(color: colors.onSurface, fontSize: 15),
                ),
                subtitle: Text(
                  '关闭后移动网络也会缓存，注意流量',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
                value: _wifiOnly,
                onChanged: (bool v) async {
                  await CacheService.setListenWifiOnly(v);
                  if (!mounted) return;
                  setState(() => _wifiOnly = v);
                  setSheet(() {});
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: const Color(0xFFFF5C5C),
                ),
                title: Text(
                  '清空已缓存歌曲',
                  style: TextStyle(color: colors.onSurface, fontSize: 15),
                ),
                subtitle: Text(
                  '只清缓存，不影响下载 / 收藏 / 歌单',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
                onTap: () {
                  // 先把 messenger / navigator 抓在手上（await 之后这块
                  // 弹层的 context 可能已经失效）。
                  final messenger = ScaffoldMessenger.of(context);
                  final nav = Navigator.of(ctx);
                  unawaited(() async {
                    await SongCache.instance.clear();
                    nav.pop();
                    messenger.showSnackBar(
                      const SnackBar(content: Text('已清空歌曲缓存')),
                    );
                  }());
                },
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }

  Future<int?> _pickLimit(BuildContext ctx, List<int> options) {
    final colors = MiuixTheme.of(ctx).colors;
    return showModalBottomSheet<int>(
      context: ctx,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '缓存上限',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            for (final v in options)
              ListTile(
                title: Text(
                  v >= 1024 ? '${v ~/ 1024} GB' : '$v MB',
                  style: TextStyle(color: colors.onSurface, fontSize: 15),
                ),
                trailing: v == _limitMb
                    ? Icon(Icons.check_rounded, color: colors.primary)
                    : null,
                onTap: () => Navigator.of(c).pop(v),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: MiuixCard(
        onPressed: _openSheet,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.cloud_download_outlined,
                size: 20,
                color: _enabled
                    ? colors.primary
                    : colors.onSurfaceVariantSummary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '边听边存',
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
              MiuixSwitch(value: _enabled, onChanged: _toggle),
            ],
          ),
        ),
      ),
    );
  }
}
