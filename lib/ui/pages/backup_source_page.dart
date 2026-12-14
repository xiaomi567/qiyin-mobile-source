import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/app_config.dart';
import '../../plugins/music_plugin.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/gd_music.dart';
import '../../services/apple_gd_api.dart';
import '../../services/huawei_api.dart';
import '../../services/qishui_direct.dart';
import '../../services/qishui_car.dart';
import '../../services/qishui_login.dart';
import '../../services/qishui_recommend.dart';
import '../../services/settings_store.dart';
import '../../services/source_check_cache.dart';
import '../../services/stats_service.dart';
import '../widgets/page_bg.dart';
import '../widgets/platform_icon.dart';
import 'player_page.dart';
import 'qishui_account_page.dart';

/// 备用音源（隐藏入口：设置页长按「关于」进入）。
///
/// 打开的音源会在播放失败时参与「跨平台换源」，关掉则不参与；
/// 每行「测试」会真实搜索 + 取流一次，直接看到接口是否可用。
class BackupSourcePage extends StatefulWidget {
  const BackupSourcePage({super.key});

  @override
  State<BackupSourcePage> createState() => _BackupSourcePageState();
}

class _BackupSourcePageState extends State<BackupSourcePage> {
  /// 汽水推荐算法的三种模式（id, 名称, 说明）
  bool _modeLoading = false;

  /// 车机协议扫码登录状态（与账号页共用，服务端保存会话）
  bool _carLogged = false;
  String _carNick = '';

  /// 华为音乐检测状态：最近一次结果 + 是否正在检测。
  HuaweiCheckReport? _hwReport;
  bool _hwChecking = false;

  /// Apple Music（GD 音乐台）检测状态。
  AppleGdCheckReport? _agReport;
  bool _agChecking = false;

  /// 网易云（小易）兜底检测状态：真实搜索 + 取流一次，结论落盘。
  bool _neteaseChecking = false;
  static const Color _neteaseRed = Color(0xFFE53935);

  /// 酷狗兜底检测状态。
  bool _kugouChecking = false;
  static const Color _kugouBlue = Color(0xFF2F7BEA);

  /// Embeat（多平台综合搜索）检测状态。
  EmbeatCheckReport? _ebReport;
  bool _ebChecking = false;

  static const Color _ebPurple = Color(0xFF8B5CF6);


  /// 汽水兜底自动开关的提示订阅。

  static const List<List<String>> _recModes = [
    ['recommend', '为你推荐'],
    ['familiar', '快乐时光'],
    ['default', 'Chill 放松'],
  ];

  /// 极简线性图标，贴图里的黑色风格。
  static const Map<String, IconData> _modeIcons = {
    'recommend': Icons.auto_awesome_outlined,
    'familiar': Icons.sentiment_satisfied_outlined,
    'default': Icons.eco_outlined,
  };

  /// 右上角登录状态徽章。
  /// 右上角登录状态徽章。
  String _recHint(String mode) {
    switch (mode) {
      case 'familiar':
        return '快乐时光：欢快、活力、派对感的歌，适合白天通勤和运动。';
      case 'recommend':
        return '为你推荐：整张歌单轮播，按你的听歌习惯挑，登录后更贴合。';
      default:
        return 'Chill 放松：轻松、舒缓、Lo-Fi 氛围，适合放空和睡前。';
    }
  }

  /// 三种推荐模式各自的强调色 / 副标题（精致版：渐变底 + 圆角图标 + 双行文字）。
  static const Map<String, Color> _modeTints = {
    'recommend': Color(0xFF7A5AF8),
    'familiar': Color(0xFFFF8A3D),
    'default': Color(0xFF2BB3A3),
  };

  static const Map<String, String> _modeSubs = {
    'recommend': '按听歌习惯',
    'familiar': '欢快 / 活力',
    'default': '舒缓 / 睡前',
  };

  Widget _modeCard(List<String> item, SettingsStore settings, dynamic colors) {
    final on = settings.qishuiRecMode == item[0];
    final tint = _modeTints[item[0]] ?? const Color(0xFF7A5AF8);
    return GestureDetector(
      onTap: () => _selectMode(item[0], settings),
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(8, 13, 8, 12),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              tint.withValues(alpha: on ? 0.24 : 0.08),
              tint.withValues(alpha: on ? 0.08 : 0.02),
            ],
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: on ? tint.withValues(alpha: 0.85) : Colors.transparent,
            width: 1.5,
          ),
          boxShadow: on
              ? <BoxShadow>[
                  BoxShadow(
                    color: tint.withValues(alpha: 0.22),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: on ? 0.24 : 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                _modeIcons[item[0]] ?? Icons.auto_awesome_outlined,
                size: 20,
                color: on
                    ? tint
                    : (colors.onSurface as Color).withValues(alpha: 0.72),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              item[1],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: on ? tint : colors.onSurface as Color,
                fontSize: 13.5,
                fontWeight: on ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _modeSubs[item[0]] ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: on
                    ? tint.withValues(alpha: 0.78)
                    : colors.onSurfaceVariantSummary as Color,
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip(bool logged, dynamic colors) {
    final color = logged
        ? const Color(0xFF17A673)
        : colors.onSurfaceVariantSummary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            logged ? '已接入' : '未接入',
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 切换推荐模式，并立刻拉一批该模式对应的汽水歌曲开始播放。
  ///
  /// 取歌走汽水插件（与主接口同一个），失败时只切模式、不打断当前播放。
  Future<void> _selectMode(String mode, SettingsStore settings) async {
    await settings.setQishuiRecMode(mode);
    if (!mounted) return;
    final manager = context.read<PluginManager>();
    // 不能只认内置汽水：EM 独占模式内置插件不创建，这里会恒为空。
    final plugin = await manager.qishuiPlayable();
    if (plugin == null || plugin.status != PluginStatus.ready) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('汽水音源还没就绪，稍后再点一次')));
      return;
    }
    final library = context.read<LibraryStore>();
    // 注意：**不再清空去重记录**。推荐过的歌（含上次启动推过的）永久跳过，
    // 清空只清搜索缓存，保证「首次点击也不出现推过的歌」。
    setState(() => _modeLoading = true);
    try {
      final batch = await QishuiRecommend.instance.nextBatch(
        plugin: plugin,
        library: library,
        mode: mode,
        size: 20,
      );
      if (!mounted) return;
      if (batch.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('汽水没取到歌，请检查登录态或稍后再试')));
        return;
      }
      final player = context.read<PlayerService>();
      // 播到队尾前自动续下一批 20 首（第 20 首播完直接接着推）
      // 用首屏这批歌真正的来源插件续推（EM 模式内置汽水为空）
      player.queueExtender = () => QishuiRecommend.instance.nextBatch(
        plugin: plugin,
        library: library,
        mode: mode,
        size: 20,
      );
      player.playTrack(batch.first, queue: batch);
      if (!mounted) return;
      Navigator.of(context).push(phonePlayerRoute<void>());
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('取歌失败：$e')));
    } finally {
      if (mounted) setState(() => _modeLoading = false);
    }
  }

  Future<void> _openQishuiLogin(SettingsStore settings) async {
    final before =
        _carLogged || QishuiCar.instance.knownLoggedIn ||
        settings.qishuiSessionId.isNotEmpty;
    // 新版：独立的抖音扫码登录页（未登录 / 二维码 / 已登录三态）
    await Navigator.of(context).push(appleRoute(const QishuiAccountPage()));
    if (!mounted) return;
    await _loadCarStatus();
    if (!mounted) return;
    setState(() {});
    final after =
        _carLogged || QishuiCar.instance.knownLoggedIn ||
        settings.qishuiSessionId.isNotEmpty;
    // 刚扫码成功：自动同步账号歌曲，并按当前推荐模式重新出一批
    if (!before && after) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已接入汽水账号，正在同步你的专属推荐…')),
      );
      await _selectMode(settings.qishuiRecMode, settings);
    }
  }

  /// 刷新车机协议登录态（扫码登录不写 sessionid，必须问网关）。
  Future<void> _loadCarStatus() async {
    final u = await QishuiCar.instance.status();
    if (!mounted) return;
    setState(() {
      _carLogged = u != null;
      _carNick = u?.nickname ?? '';
    });
  }

  /// 华为音乐：内置接口（无脚本、无插件），排在「小Q」下方。
  Widget _huaweiRowWidget(dynamic colors) {
    final on = HuaweiApi.instance.enabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(
          height: 1,
          indent: 16,
          endIndent: 16,
          color: colors.dividerLine,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: const Color(0xFFCF0A2C).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.music_note_rounded,
                  size: 16,
                  color: Color(0xFFCF0A2C),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '华为音乐',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _hwSubtitle(on),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _hwReport == null
                            ? (on
                                ? colors.primary
                                : colors.onSurfaceVariantSummary)
                            : (_hwReport!.ok
                                ? const Color(0xFF2E9E5B)
                                : const Color(0xFFC9532A)),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _hwChecking ? null : _runHuaweiCheck,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFCF0A2C).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: _hwChecking
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        )
                      : const Text(
                          '检测',
                          style: TextStyle(
                            color: Color(0xFFCF0A2C),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              MiuixSwitch(
                value: on,
                onChanged: (value) async {
                  final manager = context.read<PluginManager>();
                  final hw = manager.huawei;
                  if (hw != null) {
                    manager.setEnabled(hw, value);
                  } else {
                    await HuaweiApi.instance.setEnabled(value);
                  }
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 华为行副标题：没检测过就写能力，检测过就写结果。
  String _hwSubtitle(bool on) {
    if (_hwChecking) return '正在检测榜单 / 搜索 / 取流…';
    final r = _hwReport;
    if (r != null) return _hwLine(r);
    // 上次结论：进页面立刻可见（不用等这一轮检测）
    final snap = SourceCheckCache.instance.snapshot(SourceCheckCache.huawei);
    if (snap != null) return snap.displaySubtitle;
    return on ? '华为接口 · 三榜 / 搜索 / 取流 · 已开启' : '华为接口 · 官方三榜与搜索，已关闭';
  }

  String _hwLine(HuaweiCheckReport r) {
    final parts = <String>[
      !r.searchOk && !r.playOk
          ? '不可用'
          : (r.fullOk ? '完整版可用' : '仅试听'),
      if (r.quality.isNotEmpty && !r.fullOk) HuaweiApi.qualityLabel(r.quality),
      if (r.song.isNotEmpty) r.song,
      '${r.totalMs}ms',
    ];
    return parts.join(' · ');
  }

  Future<void> _runHuaweiCheck() => _refreshHuawei(silent: false);

  Future<void> _refreshHuawei({bool silent = false}) async {
    if (_hwChecking) return;
    if (silent) {
      SourceCheckCache.instance.markRunning(SourceCheckCache.huawei, true);
    } else {
      setState(() => _hwChecking = true);
    }
    HuaweiCheckReport? report;
    try {
      report = await HuaweiApi.instance
          .check()
          .timeout(const Duration(seconds: 20));
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hwChecking = false;
      _hwReport = report;
    });
    if (report == null) {
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('华为接口检测超时，稍后再试')),
        );
      }
      return;
    }
    await SourceCheckCache.instance.save(
      SourceCheckCache.huawei,
      subtitle: _hwLine(report),
      ok: report.searchOk && report.playOk,
      song: report.song,
    );
    if (silent || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _HuaweiCheckDialog(report: report!),
    );
  }

  // ---------------- Apple Music（GD 音乐台） ----------------

  static const Color _applePink = Color(0xFFFA243C);

  /// Apple Music：走 GD 音乐台缓存的 Apple 原声（完整 256k），
  /// 命中不到再让 GD 自动匹配跨源，排在「华为音乐」下方。
  Widget _appleGdRowWidget(dynamic colors, {bool divider = true}) {
    final manager = context.read<PluginManager>();
    final plugin = manager.apple;
    final on = plugin != null && manager.isEnabled(plugin);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (divider)
          Divider(
            height: 1,
            indent: 16,
            endIndent: 16,
            color: colors.dividerLine,
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: _applePink.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.apple,
                  size: 17,
                  color: _applePink,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Apple Music',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _agSubtitle(on),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _agReport == null
                            ? (on
                                ? colors.primary
                                : colors.onSurfaceVariantSummary)
                            : (_agReport!.fullOk
                                ? const Color(0xFF2E9E5B)
                                : const Color(0xFFC9532A)),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _agChecking ? null : _runAppleGdCheck,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _applePink.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: _agChecking
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        )
                      : const Text(
                          '检测',
                          style: TextStyle(
                            color: _applePink,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              MiuixSwitch(
                value: on,
                onChanged: (value) async {
                  if (value) {
                    // 打开 = 建实例 + 点亮插件 + 打开 GD 原声通道。
                    await manager.ensureApple();
                    final p = manager.apple;
                    if (p != null) manager.setEnabled(p, true);
                    await AppleGdApi.instance.setEnabled(true);
                  } else {
                    if (plugin != null) manager.setEnabled(plugin, false);
                    await AppleGdApi.instance.setEnabled(false);
                  }
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _agSubtitle(bool on) {
    if (_agChecking) return '正在检测曲库 / 节点 / 缓存 / 取流…';
    final r = _agReport;
    if (r != null) return _agLine(r);
    final snap = SourceCheckCache.instance.snapshot(SourceCheckCache.apple);
    if (snap != null) return snap.displaySubtitle;
    return on ? 'Apple 原声 256k · 跨源补完整版 · 已开启' : 'Apple 曲库与取流，已关闭';
  }

  String _agLine(AppleGdCheckReport r) {
    final parts = <String>[
      r.fullOk ? r.viaLabel : '取流失败',
      if (r.cacheHit) '缓存命中',
      if (r.song.isNotEmpty) r.song,
      '${r.totalMs}ms',
    ];
    return parts.join(' · ');
  }

  Future<void> _runAppleGdCheck() => _refreshApple(silent: false);

  Future<void> _refreshApple({bool silent = false}) async {
    if (_agChecking) return;
    if (silent) {
      SourceCheckCache.instance.markRunning(SourceCheckCache.apple, true);
    } else {
      setState(() => _agChecking = true);
    }
    AppleGdCheckReport? report;
    try {
      report = await AppleGdApi.instance
          .check()
          .timeout(const Duration(seconds: 30));
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _agChecking = false;
      _agReport = report;
    });
    if (report == null) {
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Apple Music 检测超时，稍后再试')),
        );
      }
      return;
    }
    await SourceCheckCache.instance.save(
      SourceCheckCache.apple,
      subtitle: _agLine(report),
      ok: report.fullOk,
      song: report.song,
    );
    if (silent || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _AppleGdCheckDialog(report: report!),
    );
  }

  // ---------------- Embeat（多平台综合搜索） ----------------

  String _ebSubtitle() {
    if (_ebChecking) return '正在检测子源 / 合并去重 / 取流…';
    final r = _ebReport;
    if (r == null) {
      return '多平台综合搜索 · 最佳结果优先 · 点歌即播';
    }
    final parts = <String>[
      r.playOk ? '${r.sourceCount} 源可用' : '取流失败',
      '${r.mergedCount} 条结果',
      if (r.dupCount > 0) '去重 ${r.dupCount}',
      '${r.totalMs}ms',
    ];
    return parts.join(' · ');
  }

  Future<void> _runEmbeatCheck() async {
    if (_ebChecking) return;
    setState(() => _ebChecking = true);
    EmbeatCheckReport? report;
    try {
      report = await GdMusic.instance
          .check()
          .timeout(const Duration(seconds: 25));
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _ebChecking = false;
      _ebReport = report;
    });
    if (report == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Embeat 检测超时，稍后再试')),
      );
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _EmbeatCheckDialog(report: report!),
    );
  }

  // ---------------- 音乐台（多平台取流） ----------------

  // ---------------- 网易云（汽水短片段兜底） ----------------

  /// 「可用音源」里的网易云：默认打开，带一次真实检测。
  /// 检测走的是**内置小易插件本体**（搜索「晴天 周杰伦」→ 取第一首直链），
  /// 跟实际兜底用的是同一条链路，不拿别的接口的成功冒充结果。
  Widget _neteaseRowWidget(dynamic colors) {
    final settings = context.watch<SettingsStore>();
    final on = settings.neteaseFallback;
    final snap = SourceCheckCache.instance.snapshot(SourceCheckCache.netease);
    String subtitle;
    Color subColor;
    if (_neteaseChecking) {
      subtitle = '正在实测网易云搜索 + 取流…';
      subColor = colors.onSurfaceVariantSummary;
    } else if (snap != null) {
      subtitle = snap.displaySubtitle;
      subColor = snap.ok ? const Color(0xFF2E9E5B) : const Color(0xFFC9532A);
    } else {
      subtitle = on
          ? '网易云 · 不参与整首兜底 · 点检测实测'
          : '网易云 · 不参与整首兜底';
      subColor = on ? colors.primary : colors.onSurfaceVariantSummary;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(
          height: 1,
          indent: 16,
          endIndent: 16,
          color: colors.dividerLine,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: _neteaseRed.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.graphic_eq_rounded,
                  size: 16,
                  color: _neteaseRed,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '网易云',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: subColor, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _neteaseChecking ? null : _runNeteaseCheck,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _neteaseRed.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: _neteaseChecking
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        )
                      : const Text(
                          '检测',
                          style: TextStyle(
                            color: _neteaseRed,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              MiuixSwitch(
                value: on,
                onChanged: (value) async {
                  await settings.setNeteaseFallback(value);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _runNeteaseCheck() => _refreshNetease(silent: false);

  Future<void> _refreshNetease({bool silent = false}) async {
    if (_neteaseChecking) return;
    if (silent) {
      SourceCheckCache.instance.markRunning(SourceCheckCache.netease, true);
    } else {
      setState(() => _neteaseChecking = true);
    }
    final sw = Stopwatch()..start();
    var ok = false;
    var song = '';
    var detail = '';
    try {
      final manager = context.read<PluginManager>();
      // 与兜底取流共用同一个专用网易云插件（用户指定脚本），真实
      // 搜索 + 取流，不再依赖恒为 null 的 manager.wy。
      final r = await manager.neteaseSelfTest();
      ok = r.ok;
      song = r.song;
      detail = r.detail;
    } catch (e) {
      detail = '超时或异常';
    }
    sw.stop();
    final line = ok
        ? '可用 · $song · ${sw.elapsedMilliseconds}ms'
        : '取流失败${detail.isEmpty ? '' : '（$detail）'} · 点检测重试';
    if (!mounted) return;
    setState(() => _neteaseChecking = false);
    await SourceCheckCache.instance.save(
      SourceCheckCache.netease,
      subtitle: line,
      ok: ok,
      song: song,
    );
    if (silent || !mounted) return;
    _toast(ok ? '网易云检测通过：$song · ${sw.elapsedMilliseconds}ms'
              : '网易云检测失败：$line');
  }

  // ---------------- 酷狗（整首兜底主音源） ----------------

  /// 「可用音源」里的酷狗：默认打开，带一次真实检测。
  Widget _kugouRowWidget(dynamic colors) {
    final settings = context.watch<SettingsStore>();
    final on = settings.kugouFallback;
    final snap = SourceCheckCache.instance.snapshot(SourceCheckCache.kugou);
    String subtitle;
    Color subColor;
    if (_kugouChecking) {
      subtitle = '正在实测酷狗搜索 + 取流…';
      subColor = colors.onSurfaceVariantSummary;
    } else if (snap != null) {
      subtitle = snap.displaySubtitle;
      subColor = snap.ok ? const Color(0xFF2E9E5B) : const Color(0xFFC9532A);
    } else {
      subtitle = on ? '酷狗整首接续 · 已开启 · 点检测实测' : '酷狗整首接续 · 已关闭';
      subColor = on ? colors.primary : colors.onSurfaceVariantSummary;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(
          height: 1,
          indent: 16,
          endIndent: 16,
          color: colors.dividerLine,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: _kugouBlue.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.music_note_rounded,
                  size: 16,
                  color: _kugouBlue,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '酷狗',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: subColor, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _kugouChecking ? null : _runKugouCheck,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _kugouBlue.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: _kugouChecking
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        )
                      : const Text(
                          '检测',
                          style: TextStyle(
                            color: _kugouBlue,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              MiuixSwitch(
                value: on,
                onChanged: (value) async {
                  await settings.setKugouFallback(value);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _runKugouCheck() async {
    if (_kugouChecking) return;
    setState(() => _kugouChecking = true);
    final sw = Stopwatch()..start();
    var ok = false;
    var song = '';
    var line = '';
    try {
      final manager = context.read<PluginManager>();
      final r = await manager
          .kugouSelfTest()
          .timeout(const Duration(seconds: 20));
      ok = r.ok;
      song = r.song;
      line = r.ok ? '酷狗取流正常 · ${r.song}' : '酷狗异常：${r.detail}';
    } catch (_) {
      line = '酷狗检测超时';
    }
    if (!mounted) return;
    setState(() => _kugouChecking = false);
    await SourceCheckCache.instance.save(
      SourceCheckCache.kugou,
      subtitle: line,
      ok: ok,
      song: song,
    );
    if (!mounted) return;
    _toast(ok ? '酷狗检测通过：$song · ${sw.elapsedMilliseconds}ms'
              : '酷狗检测失败：$line');
  }

  static const List<List<String>> _platforms = [
    ['wy', '网易云音乐', '网易云接口 · 备用取流'],
    ['sd', '汽水音乐', '汽水接口 · 主源（小Q）· 全挂时走直链'],
    ['sd2', '汽水音乐·备①', '汽水接口 · 备用（Quakerhkjp）'],
    ['sd3', '汽水音乐·备②', '汽水接口 · 备用（开心汽水）· 末位直链'],
    ['kw', '酷我音乐', '酷我接口 · 备用取流'],
    ['mg', '咪咕音乐', '咪咕接口 · 备用取流'],
    // Apple Music：官方 iTunes 搜曲库，播放走其它音源同名匹配
    ['apple', 'Apple Music', '官方曲库搜索 · 跨源播放'],
    // 汽水直连取流：不下载任何脚本，直接打 seo_track。
    // 放在咪咕下方，作为所有汽水接口失败后的最后一道兜底，可单独开关。
    ['qs_direct', '汽水音乐·直链', '免插件取流 · seo_track 免登录免签名'],
  ];

  /// 按用户要求从「可用音源」列表里移除的条目：汽水（内置小Q/备①/备②/直链）
  /// 以及网易云、酷我、咪咕。音源全部由用户自己导入（em），这里只留状态巡检。
  /// 但 [_platforms] 必须保留全量：巡检状态栏、上报、弹窗都按 id 查表，
  /// 直接删条目会让 firstWhere 抛异常、整页白屏（长按关于进不去就是这么来的）。
  static const Set<String> _hiddenPlatforms = {
    'sd',
    'sd2',
    'sd3',
    'qs_direct',
    'wy',
    'kw',
    'mg',
  };

  static final List<List<String>> _visiblePlatforms = [
    for (final row in _platforms)
      if (!_hiddenPlatforms.contains(row[0])) row,
  ];

  final Map<String, String> _testing = {};
  final Map<String, bool> _online = {};
  final Map<String, int> _latency = {};

  /// 累计音质请求（服务端 reports 聚合）：总数 / 成功 / 失败。
  final Map<String, int> _qTotal = {};
  final Map<String, int> _qOk = {};
  final Map<String, int> _qFail = {};

  int get _qAll => _qTotal.values.fold(0, (a, b) => a + b);
  int get _qOkAll => _qOk.values.fold(0, (a, b) => a + b);
  int get _qFailAll => _qFail.values.fold(0, (a, b) => a + b);

  bool _autoChecking = false;

  /// 重点监控的备用接口（进入页面读取缓存状态，手动刷新才巡检）。
  /// 汽水按「主源 → 备① → 备②」顺序排列。
  static const List<String> _monitored = [
    'wy',
    'sd',
    'apple',
  ];

  @override
  void initState() {
    super.initState();
    // 检测结果缓存：进页面直接拿上次结论（本地几十毫秒），
    // 不再「空白 → 点检测 → 等 10~30 秒」。
    SourceCheckCache.instance.addListener(_onCacheChanged);
    unawaited(SourceCheckCache.instance.init());
    // 进入页面只读服务端缓存的状态（纯 HTTP）：
    // 不再自动跑四个接口的搜索+取流巡检——QuickJS 取流会占住 UI 线程，
    // 正好撞上页面入场/首次滑动，看起来就是「长按关于卡顿」。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 进页面就拉（不再等 240ms）：两项都是纯 HTTP，早发早回，
      // 用户滑到状态栏时数值已经在了。
      unawaited(_loadRemoteStatus());
      unawaited(_loadCarStatus());
      // 华为音乐接口开关（本地 prefs，读一次即可）
      HuaweiApi.instance.loadEnabled();
      // 后台静默刷新过期的检测结果：用户看到的永远是缓存，
      // 刷完自己变成新的，不需要退出软件重进。
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted) unawaited(_silentRefresh());
      });
    });
  }

  void _onCacheChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    SourceCheckCache.instance.removeListener(_onCacheChanged);
    super.dispose();
  }

  /// 后台静默刷新：只跑「过期 / 没有结果」的那几项，且串行执行，
  /// 不弹窗、不占界面，让行内副标题自己变新。
  Future<void> _silentRefresh() async {
    final cache = SourceCheckCache.instance;
    if (cache.anyRunning) return;
    // 三项并发：以前串行等完华为再等 Apple 再等 JOOX，真实结果要
    // 十几秒才全部回到界面上；现在只等最慢的一项。
    await Future.wait([
      if (cache.staleOf(SourceCheckCache.huawei)) _refreshHuawei(silent: true),
      if (cache.staleOf(SourceCheckCache.apple)) _refreshApple(silent: true),
      // 网易云 / 酷狗兜底已取消，不再静默检测。
    ]);
  }

  /// 轻提示：默认 3 秒（汽水兜底自动开关就用这个时长）。
  void _toast(String message, {Duration duration = const Duration(seconds: 3)}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: duration,
        ),
      );
  }

  /// 拉取最近一次上报的接口状态 + 累计音质请求（不发插件请求）。
  Future<void> _loadRemoteStatus() async {
    // 两个接口并行拉：以前串行，慢的时候要等两倍时间，进页面状态栏
    // 一直是「--」。现在只等最慢那一个。
    final results = await Future.wait([
      StatsService.instance.fetchBackupStatus(),
      StatsService.instance.fetchQualitySummary(),
    ]);
    final data = results[0] as Map<String, dynamic>?;
    final quality = results[1] as Map<String, dynamic>?;
    if (!mounted) return;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    setState(() {
      if (quality != null) {
        for (final entry in quality.entries) {
          final total = (entry.value['total'] as num?)?.toInt() ?? 0;
          if (total <= 0) continue;
          _qTotal[entry.key] = total;
          _qOk[entry.key] = (entry.value['ok'] as num?)?.toInt() ?? 0;
          _qFail[entry.key] = (entry.value['fail'] as num?)?.toInt() ?? 0;
        }
      }
      if (data == null) return;
      for (final id in _monitored) {
        final it = data[id];
        if (it == null) continue;
        final ok = it['online'] == true;
        final ms = (it['ms'] as num?)?.toInt() ?? 0;
        final at = (it['at'] as num?)?.toInt() ?? 0;
        final mins = at > 0 && at <= nowSec ? (nowSec - at) ~/ 60 : -1;
        _online[id] = ok;
        _latency[id] = ms;
        _testing[id] = ok
            ? '在线 ${ms}ms${mins >= 0 ? ' · $mins分钟前' : ''}'
            : '上次上报离线';
      }
    });
  }

  /// 巡检/单测时逐项上报：某个接口测完立刻同步到网页，
  /// 不用等四个全部测完（中途退出页面也不会丢已测结果）。
  void _reportOne(String id) {
    final name = _platforms.firstWhere((p) => p[0] == id)[1];
    final ok = _online[id] == true;
    StatsService.instance.reportBackup({
      id: {
        'name': name,
        'online': ok,
        'ms': _latency[id] ?? 0,
        'at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'msg': ok ? '可用' : (_testing[id] ?? '不可用'),
      },
    });
  }

  /// 找到平台对应的插件本体。
  ///
  /// 必须用插件本体：`pluginForSource('wy')` 在 wy 未就绪时会回退到
  /// 落雪源（lx），而落雪源对 wy 的搜索立即返回空，会把好的接口
  /// 误报成「搜索无结果」。这里直接用各平台的内置 MusicFree 插件，
  /// 未就绪时现场初始化后再测。
  MusicPlugin? _pluginForProbe(String id, PluginManager manager) {
    switch (id) {
      case 'wy':
        if (manager.wy != null) return manager.wy;
        break;
      case 'sd':
        if (manager.qishui != null) return manager.qishui;
        break;
      case 'sd2':
        if (manager.qishuiB != null) return manager.qishuiB;
        break;
      case 'sd3':
        if (manager.qishuiC != null) return manager.qishuiC;
        break;
      case 'apple':
        if (manager.apple != null) return manager.apple;
        break;
      case 'kg':
        if (manager.kugou != null) return manager.kugou;
        break;
    }
    // tx 等其余平台：用户导入的插件优先，最后才走通用回退链。
    for (final plugin in manager.customPlugins) {
      if (plugin.sources.any((e) => e.id == id)) return plugin;
    }
    return manager.pluginForSourceLoose(id);
  }

  Future<({bool ok, int ms, String msg})> _probe(String id) async {
    // 内置直链不是插件：直接打 seo_track 探活
    if (id == 'qs_direct') {
      final ms = await QishuiDirect.instance.ping();
      return ms >= 0
          ? (
              ok: true,
              ms: ms,
              msg:
                  '在线 $ms'
                  'ms',
            )
          : (ok: false, ms: 0, msg: '不可用');
    }
    final manager = context.read<PluginManager>();
    if (id == 'apple') {
      final p = manager.apple;
      if (p == null) return (ok: false, ms: 0, msg: '未加载');
      if (p.status != PluginStatus.ready) {
        await p.initialize();
      }
      final watch = Stopwatch()..start();
      try {
        final list = await p
            .search('apple', 'love')
            .timeout(const Duration(seconds: 8));
        if (list.isEmpty) {
          watch.stop();
          return (ok: false, ms: watch.elapsedMilliseconds, msg: '曲库搜索无结果');
        }
        // 真取一次流：Apple 原声缓存优先，没命中就跨源
        final first = list.first;
        final info = await AppleGdApi.instance
            .playInfo(
              id: first.id,
              title: first.title,
              artist: first.artist,
              album: first.album,
              durationMs: first.duration?.inMilliseconds ?? 0,
              refresh: true,
            )
            .timeout(const Duration(seconds: 10));
        watch.stop();
        final ok = info.url != null && info.url!.isNotEmpty;
        return (
          ok: ok,
          ms: watch.elapsedMilliseconds,
          msg: ok
              ? '曲库 + 取流可用 · ${info.via == 'apple' ? 'Apple 原声 256k' : '跨源 320k'}'
              : '曲库在线 · 取流失败',
        );
      } catch (e) {
        watch.stop();
        return (ok: false, ms: watch.elapsedMilliseconds, msg: '不可用');
      }
    }
    final plugin = _pluginForProbe(id, manager);
    if (plugin == null) return (ok: false, ms: 0, msg: '无可用插件');
    final watch = Stopwatch()..start();
    try {
      // 让出一帧再拉起插件：QuickJS 运行时创建是同步的，
      // 直接跑会占住 UI 线程，表现为进入页面卡一下。
      await Future<void>.delayed(const Duration(milliseconds: 16));
      if (plugin.status != PluginStatus.ready) {
        await plugin.initialize().timeout(const Duration(seconds: 12));
      }
      final list = await plugin
          .search(id, '晴天', page: 1)
          .timeout(const Duration(seconds: 10));
      if (list.isEmpty) {
        watch.stop();
        return (ok: false, ms: watch.elapsedMilliseconds, msg: '搜索无结果');
      }
      final quality = manager.preferredQuality(id, '320k');
      final url = await plugin
          .resolveUrl(list.first, quality)
          .timeout(const Duration(seconds: 10));
      watch.stop();
      if (url == null || url.isEmpty) {
        return (ok: false, ms: watch.elapsedMilliseconds, msg: '取流失败');
      }
      return (ok: true, ms: watch.elapsedMilliseconds, msg: '可用');
    } catch (e) {
      watch.stop();
      return (ok: false, ms: watch.elapsedMilliseconds, msg: '不可用');
    }
  }

  /// 备用音源 → music-lib 网关平台 key（用于补音质）
  static const Map<String, String> _mlMap = {
    'wy': 'netease',
    'kg': 'kugou',
    'kw': 'kuwo',
    'mg': 'migu',
    'sd': 'soda',
    'bili': 'bilibili',
    'qs_direct': 'soda',
  };

  Future<void> _test(String id) async {
    setState(() => _testing[id] = '检测中…');
    final result = await _probe(id);
    // 探测成功后补一次音质（走 music-lib 网关，取首曲码率/格式）
    var quality = '';
    final mlKey = _mlMap[id];
    if (result.ok && mlKey != null) {
      try {
        final r =
            await Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 25),
              ),
            ).get(
              '${AppConfig.serverBase}/api/ml/ping',
              queryParameters: {'p': mlKey, 'sharecode': AppConfig.shareCode},
            );
        final m = r.data is Map ? r.data as Map : const {};
        final br = m['br'];
        final ext = '${m['ext'] ?? ''}';
        var q = '';
        if (br is num && br > 0) {
          q = br >= 1000
              ? '${(br / 1000).toStringAsFixed(1)}Mbps'
              : '${br.toInt()}k';
        }
        if (ext.isNotEmpty) {
          q = q.isEmpty ? ext.toUpperCase() : '$q ${ext.toUpperCase()}';
        }
        quality = q;
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _online[id] = result.ok;
      _latency[id] = result.ms;
      _testing[id] = result.ok
          ? '在线 ${result.ms}ms${quality.isEmpty ? '' : ' · $quality'}'
          : result.msg;
    });
    _reportOne(id);
    if (mounted && _probeDialogs.contains(id)) {
      await showDialog<void>(
        context: context,
        builder: (_) => _ProbeResultDialog(
          name: _platformName(id),
          id: id,
          ok: result.ok,
          ms: result.ms,
          detail: result.msg,
          quality: quality,
        ),
      );
    }
  }

  /// 点「检测」后直接弹结果弹窗的音源（汽水备①/②、Apple Music）。
  static const Set<String> _probeDialogs = {'sd2', 'sd3', 'apple'};

  String _platformName(String id) {
    for (final row in _platforms) {
      if (row[0] == id) return row[1];
    }
    return id;
  }

  int get _onlineCount => _monitored.where((e) => _online[e] == true).length;

  int get _avgLatency {
    final values = _monitored
        .where((e) => _online[e] == true)
        .map((e) => _latency[e] ?? 0)
        .where((e) => e > 0)
        .toList();
    if (values.isEmpty) return 0;
    return (values.reduce((a, b) => a + b) / values.length).round();
  }

  /// 备用音源页里「独立插件」型音源（Apple / 汽水备① / 汽水备②）。
  MusicPlugin? _backupPluginOf(String id, PluginManager manager) {
    switch (id) {
      case 'apple':
        return manager.apple;
      case 'sd2':
        return manager.qishuiB;
      case 'sd3':
        return manager.qishuiC;
    }
    return null;
  }

  Widget _statusCell(String id, String name, MiuixColors colors) {
    final known = _online.containsKey(id);
    final ok = _online[id] == true;
    final busy =
        (_testing[id] ?? '').contains('巡检') ||
        (_testing[id] ?? '').contains('检测');
    final dot = busy
        ? const Color(0xFFE0A63A)
        : !known
        ? colors.outline
        : (ok ? const Color(0xFF31C27C) : const Color(0xFFE05C5C));
    return Column(
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            PlatformIcon(
              platform: detectPlatform([name, id]),
              size: 26,
              showTile: false,
            ),
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          name.replaceAll('音乐', ''),
          style: TextStyle(color: colors.onSurface, fontSize: 10.5),
        ),
        const SizedBox(height: 2),
        Text(
          busy
              ? '检测中'
              : !known
              ? '未检测'
              : (ok ? '${_latency[id] ?? 0}ms' : '离线'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: busy || !known
                ? colors.onSurfaceVariantSummary
                : (ok ? const Color(0xFF31C27C) : const Color(0xFFE05C5C)),
            fontSize: 10,
          ),
        ),
        if ((_qTotal[id] ?? 0) > 0) ...[
          const SizedBox(height: 2),
          Text(
            '累计 ${_qTotal[id]} 次',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 9.5,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final settings = context.watch<SettingsStore>();
    final manager = context.read<PluginManager>();
    final order = settings.crossSourceOrder;

    void toggle(String id, bool on) {
      final next = List<String>.from(order);
      if (on) {
        if (!next.contains(id)) next.add(id);
      } else {
        next.remove(id);
      }
      settings.setCrossSourceOrder(next);
      manager.crossSourceOrder = List<String>.from(next);
    }

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '备用音源',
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
          // 顶部说明卡：渐变 + 大标题 + 开关（精致版）
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[Color(0x1F3B7BFF), Color(0x0AB06BFF)],
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: colors.primary.withValues(alpha: 0.18),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          Icons.swap_horiz_rounded,
                          size: 19,
                          color: colors.primary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '接口备用音源',
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '当前音源播不了，自动换平台重试',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      MiuixSwitch(
                        value: settings.crossSource,
                        onChanged: (value) {
                          settings.setCrossSource(value);
                          manager.crossSourceEnabled = value;
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '打开的音源会作为备用接口：播放失败时用「歌名 + 歌手」'
                    '在其他已打开的平台重新取流。点每一项的「测试」可立即验证能否搜索并取流。',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          MiuixSmallTitle('接口状态监控'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
                child: Column(
                  children: [
                    Row(
                      children: [
                        for (final id in _monitored)
                          Expanded(
                            child: _statusCell(
                              id,
                              _platforms.firstWhere((p) => p[0] == id)[1],
                              colors,
                            ),
                          ),
                      ],
                    ),
                    Divider(height: 18, color: colors.dividerLine),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.show_chart_rounded,
                            size: 13,
                            color: colors.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '累计音质请求 $_qAll 次',
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '成功 $_qOkAll · 失败 $_qFailAll',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _online.isEmpty
                                ? colors.outline
                                : (_onlineCount == _monitored.length
                                      ? const Color(0xFF31C27C)
                                      : const Color(0xFFE0A63A)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _online.isEmpty
                              ? '等待巡检…'
                              : '在线 $_onlineCount/${_monitored.length} · 平均 ${_avgLatency}ms',
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 11.5,
                          ),
                        ),
                        const Spacer(),
                        if (_autoChecking)
                          Text(
                            '巡检中…',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          // 常驻音源：Apple Music / 汽水兜底。
          // 这两项不藏、不等解锁 —— 之前整块被一条「内置源已移除」的说明卡
          // 顶掉，用户在备用音源里根本找不到它们。
          const MiuixSmallTitle('可用音源'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 酷狗 / 网易云兜底已按需求取消，不再显示对应开关与检测按钮。
                  _appleGdRowWidget(colors, divider: false),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                child: Text(
                  '酷狗 / 网易云整首兜底均已取消：汽水试听片段、QQ 音乐 / '
                  '酷我音乐播放失败时不再由其它平台接续整首，直接走下面的'
                  '备用音源换源；换不到就自动跳过。'
                  '其余内置源（小Q / 华为 / 多平台）已收起，导入的音源照常可用。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12,
                    height: 1.6,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 汽水音乐车机版扫码登录。
///
/// 二维码内容就是官方下发的 `qrcode_index_url`（与车机版屏幕上的完全一致），
/// 手机汽水音乐 App 扫码 → 确认 → 这里轮询到 confirmed 后回传 sessionid。
class _QishuiLoginDialog extends StatefulWidget {
  const _QishuiLoginDialog();

  @override
  State<_QishuiLoginDialog> createState() => _QishuiLoginDialogState();
}

class _QishuiLoginDialogState extends State<_QishuiLoginDialog> {
  QishuiQr? _qr;
  QishuiQrStatus? _status;
  Timer? _timer;
  bool _loading = true;
  String? _extracted;
  final _manual = TextEditingController();

  String _mask(String v) =>
      v.length <= 10 ? v : '${v.substring(0, 4)}…${v.substring(v.length - 4)}';

  @override
  void initState() {
    super.initState();
    _create();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _manual.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    _timer?.cancel();
    setState(() {
      _loading = true;
      _status = null;
    });
    final qr = await QishuiLogin.instance.createQr();
    if (!mounted) return;
    setState(() {
      _qr = qr;
      _loading = false;
    });
    if (!qr.ok) return;
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _poll());
  }

  Future<void> _poll() async {
    final qr = _qr;
    if (qr == null || !qr.ok) return;
    final st = await QishuiLogin.instance.check(qr.token);
    if (!mounted) return;
    setState(() => _status = st);
    if (st.state == QishuiQrState.confirmed &&
        (st.sessionId?.isNotEmpty ?? false)) {
      _timer?.cancel();
      Navigator.of(context).pop(st.sessionId);
    } else if (st.state == QishuiQrState.expired) {
      _timer?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final qr = _qr;
    final st = _status;
    return AlertDialog(
      backgroundColor: colors.surface,
      title: const Text('汽水音乐扫码登录', style: TextStyle(fontSize: 16)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '用手机汽水音乐 App 扫下方二维码，确认后自动完成登录。',
              style: TextStyle(fontSize: 12.5, height: 1.6),
            ),
            const SizedBox(height: 12),
            Center(
              child: _loading
                  ? const SizedBox(
                      width: 180,
                      height: 180,
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : (qr != null && qr.ok)
                  ? Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: QrImageView(
                        data: qr.scanUrl,
                        version: QrVersions.auto,
                        size: 180,
                        backgroundColor: Colors.white,
                      ),
                    )
                  : SizedBox(
                      width: 180,
                      height: 120,
                      child: Center(
                        child: Text(
                          qr?.message ?? '二维码获取失败',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Text(
                st == null ? (qr?.ok == true ? '等待扫码…' : '') : st.message,
                style: TextStyle(
                  color: st?.state == QishuiQrState.scanned
                      ? colors.primary
                      : colors.onSurfaceVariantSummary,
                  fontSize: 12.5,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bolt_rounded, size: 15, color: colors.primary),
                      const SizedBox(width: 5),
                      Text(
                        '自动获取通道',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      if (_extracted != null)
                        Text(
                          '已识别',
                          style: TextStyle(
                            color: colors.primary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '扫码被限流时用这条：把汽水车机版登录后的整段 Cookie'
                    '（或抓包里的 sessionid）粘贴到下框，会自动识别出会话。',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _manual,
                    maxLines: 3,
                    minLines: 2,
                    style: const TextStyle(fontSize: 11.5),
                    onChanged: (v) {
                      final hit = QishuiLogin.extractSessionId(v);
                      if (hit != _extracted) setState(() => _extracted = hit);
                    },
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: colors.surface,
                      hintText: 'a=1; sessionid=v02xxxxxx…; b=2',
                      hintStyle: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: colors.dividerLine),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: colors.dividerLine),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _extracted == null
                              ? '粘贴后自动识别 sessionid'
                              : '已识别 ${_mask(_extracted!)}',
                          style: TextStyle(
                            color: _extracted == null
                                ? colors.onSurfaceVariantSummary
                                : colors.primary,
                            fontSize: 11,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 32,
                        child: MiuixButton(
                          onPressed: _extracted == null
                              ? null
                              : () => Navigator.of(
                                  context,
                                ).pop(_manual.text.trim()),
                          child: const Text(
                            '直接登录',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : _create,
          child: const Text('刷新二维码'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 华为音乐检测结果弹窗：逐项列出接口、耗时与实测音质。
class _HuaweiCheckDialog extends StatelessWidget {
  const _HuaweiCheckDialog({required this.report});

  final HuaweiCheckReport report;

  static const Color _red = Color(0xFFCF0A2C);
  static const Color _green = Color(0xFF2E9E5B);
  static const Color _amber = Color(0xFFC98A20);

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final mainColor = report.ok
        ? _green
        : (report.searchOk ? _amber : _red);
    return AlertDialog(
      backgroundColor: colors.surface,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      title: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: _red.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.music_note_rounded, size: 16, color: _red),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('华为音乐检测', style: TextStyle(fontSize: 16)),
          ),
          Text(
            '${report.totalMs}ms',
            style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariantSummary),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: mainColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    !report.searchOk && !report.playOk
                        ? '接口不可用'
                        : (report.fullOk
                            ? '接口可用 · 可播完整版'
                            : '接口可用 · 仅试听'),
                    style: TextStyle(
                      color: mainColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _summary(),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final item in report.items) _item(context, item, colors),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  String _summary() {
    final parts = <String>[];
    parts.add(report.fullOk ? '整首走跨源匹配' : '跨源未匹配到完整版');
    if (report.quality.isNotEmpty) {
      parts.add('实测音质 ${HuaweiApi.qualityLabel(report.quality)}');
    }
    if (report.maxQuality.isNotEmpty &&
        report.maxQuality != report.quality) {
      parts.add('曲库最高 ${HuaweiApi.qualityLabel(report.maxQuality)}');
    }
    if (report.auditionMs > 0) {
      parts.add('未登录仅 ${(report.auditionMs / 1000).round()} 秒试听');
    } else if (report.playOk) {
      parts.add('完整播放');
    }
    if (report.song.isNotEmpty) parts.add(report.song);
    return parts.isEmpty ? '未取到可用曲目' : parts.join(' · ');
  }

  Widget _item(BuildContext context, HuaweiCheckItem item, dynamic colors) {
    final color = item.ok ? _green : _red;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            item.ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.detail,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ),
          ),
          Text(
            '${item.ms}ms',
            style: TextStyle(
              fontSize: 11,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Apple Music（GD 音乐台）检测结果弹窗。
class _AppleGdCheckDialog extends StatelessWidget {
  const _AppleGdCheckDialog({required this.report});

  final AppleGdCheckReport report;

  static const Color _pink = Color(0xFFFA243C);
  static const Color _green = Color(0xFF2E9E5B);
  static const Color _amber = Color(0xFFC98A20);

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final mainColor = report.fullOk
        ? (report.cacheHit ? _green : _amber)
        : _pink;
    return AlertDialog(
      backgroundColor: colors.surface,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      title: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: _pink.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.apple, size: 17, color: _pink),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('Apple Music 检测', style: TextStyle(fontSize: 16)),
          ),
          Text(
            '${report.totalMs}ms',
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: mainColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    report.fullOk
                        ? (report.cacheHit
                            ? '可用 · Apple 原声完整版'
                            : '可用 · 跨源完整版')
                        : '取流不可用',
                    style: TextStyle(
                      color: mainColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _summary(),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final item in report.items) _item(item, colors),
            if (report.songs.isNotEmpty) ...[
              const SizedBox(height: 10),
              Divider(height: 1, color: colors.dividerLine),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '曲目检测',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${report.playableCount}/${report.songs.length} 可播',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              for (final song in report.songs) _songRow(song, colors),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  String _summary() {
    final parts = <String>[];
    if (report.fullOk) {
      parts.add(report.viaLabel);
      parts.add(report.cacheHit ? '缓存命中 Apple 原声' : '缓存未命中，已自动跨源');
    } else {
      parts.add('缓存与自动匹配都未取到音频');
    }
    parts.add('曲库搜索${report.searchOk ? '正常' : '异常'}');
    parts.add('取流节点${report.gdOk ? '正常' : '异常'}');
    if (report.song.isNotEmpty) parts.add(report.song);
    return parts.join(' · ');
  }

  /// 单曲一行：歌名 - 歌手，右侧是实际音质（Apple 原声 256k / 跨源 320k / 无源）。
  Widget _songRow(AppleGdSongResult song, dynamic colors) {
    final color = song.ok ? _green : _pink;
    final title = song.artist.isEmpty
        ? song.name
        : '${song.name} - ${song.artist}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            song.ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: colors.onSurface),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              song.qualityLabel,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(AppleGdCheckItem item, dynamic colors) {
    final color = item.ok ? _green : _pink;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            item.ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.detail,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ),
          ),
          Text(
            '${item.ms}ms',
            style: TextStyle(
              fontSize: 11,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }
}

/// 备用音源单项检测结果（汽水备①/备②、Apple Music）。
class _ProbeResultDialog extends StatelessWidget {
  const _ProbeResultDialog({
    required this.name,
    required this.id,
    required this.ok,
    required this.ms,
    required this.detail,
    required this.quality,
  });

  final String name;
  final String id;
  final bool ok;
  final int ms;
  final String detail;
  final String quality;

  static const Color _green = Color(0xFF2E9E5B);
  static const Color _red = Color(0xFFC9532A);

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final color = ok ? _green : _red;
    return AlertDialog(
      backgroundColor: colors.surface,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      title: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 20,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text('$name 检测', style: const TextStyle(fontSize: 16)),
          ),
          Text(
            ms > 0 ? '${ms}ms' : '—',
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              ok ? '可用 · 能搜索也能取流' : '不可用',
              style: TextStyle(
                color: color,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 10),
          _line(colors, '源', name),
          _line(colors, '结果', detail),
          if (quality.isNotEmpty) _line(colors, '音质', quality),
          _line(colors, '耗时', ms > 0 ? '${ms}ms' : '—'),
          if (id == 'apple')
            _line(
              colors,
              '取流',
              'Apple 原声 256k 优先，没命中自动跨源 320k，最后 30 秒试听兜底',
            ),
          if (id == 'sd2' || id == 'sd3')
            _line(colors, '说明', '汽水接口备用通道，主源失败时按顺序接管'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  Widget _line(dynamic colors, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 42,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12,
                height: 1.45,
                color: colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Embeat（多平台综合搜索）检测结果。
class _EmbeatCheckDialog extends StatelessWidget {
  const _EmbeatCheckDialog({required this.report});

  final EmbeatCheckReport report;

  static const Color _purple = Color(0xFF8B5CF6);
  static const Color _green = Color(0xFF2E9E5B);

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final mainColor = report.playOk ? _green : _purple;
    return AlertDialog(
      backgroundColor: colors.surface,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      title: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: _purple.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.auto_awesome_rounded,
              size: 16,
              color: _purple,
            ),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('Embeat 检测', style: TextStyle(fontSize: 16)),
          ),
          Text(
            '${report.totalMs}ms',
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: mainColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    report.playOk
                        ? '综合检索可用 · ${report.sourceCount} 个平台参与'
                        : '综合检索不可用',
                    style: TextStyle(
                      color: mainColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _summary(),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final item in report.items) _item(item, colors),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  String _summary() {
    final parts = <String>[
      '合并 ${report.mergedCount} 条',
      if (report.dupCount > 0) '去掉 ${report.dupCount} 条重复',
    ];
    if (report.song.isNotEmpty) parts.add(report.song);
    return parts.join(' · ');
  }

  Widget _item(EmbeatCheckItem item, dynamic colors) {
    final color = item.ok ? _green : const Color(0xFFC9532A);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            item.ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.detail,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ),
          ),
          Text(
            '${item.ms}ms',
            style: TextStyle(
              fontSize: 11,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }
}
