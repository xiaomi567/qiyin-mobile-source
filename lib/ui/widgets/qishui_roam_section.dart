import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/bubble_pro_service.dart';
import '../../services/player_service.dart';
// 官方场景封面走网络图，errorBuilder 兜底图标。
import '../../services/qishui_car.dart';
import '../pages/qishui_qr_login_page.dart';

/// 首页「汽水推荐漫游」整块（对齐气泡水Pro 智能推荐面板样式）。
///
/// 直接对接气泡水Pro 推荐流：
/// - 顶部问候卡（时段问候 + 汽水账号昵称 + 扫码登录入口 + 每日宜文案）
/// - 三种模式：新鲜 / 熟悉 / 默认
/// - 按风格漫游：动态取自气泡水Pro 官方 45 场景目录（/api/qs/feed/modes），
///   三列卡片 + 内置语义图标 + 柔配色，第一张固定「猜你喜欢」；对齐首页板块。
/// 点任意入口拉取一批（30 首）并设置推荐队列，播完自动续同风格。
class QishuiRoamSection extends StatefulWidget {
  const QishuiRoamSection({super.key});

  @override
  State<QishuiRoamSection> createState() => _QishuiRoamSectionState();
}

class _QishuiRoamSectionState extends State<QishuiRoamSection> {
  String? _loadingKey;

  /// 汽水账号（昵称 / 头像取自网关会话，未登录为空）。
  QishuiCarUser? _qsUser;

  /// 气泡水Pro 官方「按风格漫游」场景目录（45 个，带封面）。
  /// 首帧后再拉取，避免与首页首屏抢主线程。
  List<BpMode> _feedModes = const <BpMode>[];

  @override
  void initState() {
    super.initState();
    // 1.51f：登录态查询延迟到首帧后 500ms——它是读取网关会话的 IO，
    // 首屏窗口内不做，避免与首页首帧 / 图片解码抢主线程。
    Future<void>.delayed(const Duration(milliseconds: 500), () {
      if (mounted) unawaited(_loadQsUser());
    });
    // 官方场景目录同样错峰到首帧后 350ms，拉取 45 个场景 + 封面。
    Future<void>.delayed(const Duration(milliseconds: 350), () {
      if (mounted) unawaited(_loadModes());
    });
  }

  Future<void> _loadQsUser() async {
    final u = await QishuiCar.instance.status();
    if (mounted) setState(() => _qsUser = u);
  }

  Future<void> _loadModes() async {
    final modes = await BubbleProService.instance.feedModes();
    if (mounted && modes.isNotEmpty) setState(() => _feedModes = modes);
  }

  /// 右上角扫码登录：复用栖音现成的汽水扫码页（与漫游共用网关会话）。
  Future<void> _openLogin() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const QishuiQrLoginPage()),
    );
    if (ok == true) await _loadQsUser();
  }

  /// 三种推荐模式
  static const List<_Mode> _modes = <_Mode>[
    _Mode('新鲜模式', 'fresh', Icons.explore_rounded, '发现没听过的歌'),
    _Mode('熟悉模式', 'familiar', Icons.favorite_rounded, '都是你爱的味道'),
    _Mode('默认模式', 'default', Icons.graphic_eq_rounded, '汽水为你精选'),
  ];

  /// 按风格漫游：名称 -> (scene id, 图标, 颜色)
  static const List<_Scene> _scenes = <_Scene>[
    _Scene('猜你喜欢', null, Icons.auto_awesome_rounded, 0xFFFF7BA2),
    _Scene('Chill放松', '3', Icons.self_improvement_rounded, 0xFF8E9CFF),
    _Scene('快乐时光', '5', Icons.sentiment_very_satisfied_rounded, 0xFFFFB340),
    _Scene('通勤必听', '1', Icons.directions_subway_rounded, 0xFF38C9A0),
    _Scene('驾车', '33', Icons.directions_car_rounded, 0xFF5AA9FF),
    _Scene('洗澡', '41', Icons.shower_rounded, 0xFF3FC7DE),
    _Scene('夜晚', '40', Icons.nights_stay_rounded, 0xFFA986FF),
    _Scene('DJ模式', '7', Icons.audiotrack_rounded, 0xFFFF6BA9),
    _Scene('治愈', '21', Icons.spa_rounded, 0xFF38C9A0),
  ];

  Future<void> _pick({
    required String key,
    required String label,
    String? scene,
    String preference = 'default',
  }) async {
    if (_loadingKey != null) return;
    setState(() => _loadingKey = key);
    try {
      final tracks = await BubbleProService.instance
          .feed(scene: scene, preference: preference);
      if (!mounted) return;
      if (tracks.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$label 暂时没取到推荐')),
        );
        return;
      }
      final list = tracks.map(BubbleProService.toTrack).toList();
      // 播完 30 首自动续同风格下一批：refresh=true 破缓存拿新批，
      // 若服务端恰好返回与队列重合的批（uid 去重后补不进），重试最多 3 次。
      final player = context.read<PlayerService>();
      player.queueExtender = () async {
        // 已经进过队列的 uid：续批只认带新歌的批，避免同一批被反复追加却
        // 被 player 去重成 0 首、播完就停。
        final seen = player.queue.map((e) => e.uid).toSet();
        for (var i = 0; i < 4; i++) {
          try {
            final more = await BubbleProService.instance.feed(
              scene: scene,
              preference: preference,
              refresh: true,
            );
            final converted = more.map(BubbleProService.toTrack).toList();
            if (converted.any((t) => !seen.contains(t.uid))) return converted;
          } catch (_) {}
          if (i < 3) {
            await Future<void>.delayed(Duration(milliseconds: 300 * (i + 1)));
          }
        }
        return const <MusicTrack>[];
      };
      player.playTrack(list.first, queue: list);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$label · ${list.length} 首')),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$label 暂时没取到推荐')),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _greetingBanner(),
        const SizedBox(height: 18),
        _sectionTitle('选个模式听歌吧', Icons.tune_rounded),
        const SizedBox(height: 12),
        _modeRow(),
        const SizedBox(height: 20),
        _sectionTitle('按风格漫游', Icons.auto_awesome_rounded),
        const SizedBox(height: 12),
        _styleGrid(),
      ],
    );
  }

  /// 问候卡：浅色系渐变（与首页各板块同一套浅色主题），左侧问候 +
  /// 右侧汽水账号头像 / 扫码登录 / 日期，铺满整块。文字全部走主题色，
  /// 浅色 / 深色模式下都清晰。
  Widget _greetingBanner() {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final who = _greeting();
    final logged = _qsUser != null && _qsUser!.nickname.isNotEmpty;
    final name = logged ? _qsUser!.nickname : '听友';
    final now = DateTime.now();
    const weeks = <String>[
      '周一',
      '周二',
      '周三',
      '周四',
      '周五',
      '周六',
      '周日',
    ];
    final week = weeks[now.weekday - 1];

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          colors: [
            scheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
            scheme.tertiary.withValues(alpha: isDark ? 0.13 : 0.08),
            scheme.surfaceContainerHighest.withValues(
              alpha: isDark ? 0.25 : 0.55,
            ),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$who，$name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '把今天的疲惫，交给旋律',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.09),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Text(
                      _yiLine(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            // 右侧账号区：头像 + 扫码登录胶囊 + 日期，铺满右边整块。
            SizedBox(
              width: 86,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  GestureDetector(
                    onTap: _openLogin,
                    child: Container(
                      width: 54,
                      height: 54,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scheme.primary.withValues(alpha: 0.14),
                        border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.38),
                          width: 1.5,
                        ),
                      ),
                      child: logged && _qsUser!.avatar.isNotEmpty
                          ? Image.network(
                              _qsUser!.avatar,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Icon(
                                Icons.person_rounded,
                                color: scheme.primary,
                                size: 26,
                              ),
                            )
                          : Icon(
                              Icons.person_rounded,
                              color: scheme.primary,
                              size: 26,
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: _openLogin,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.qr_code_rounded,
                            size: 12,
                            color: scheme.onPrimary,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            logged ? '已登录' : '扫码登录',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: scheme.onPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${now.month}月${now.day}日 $week',
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 11) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    if (h < 22) return '晚上好';
    return '夜深了';
  }

  String _yiLine() {
    const lines = <String>[
      '今天宜听歌，宜放空，宜被旋律温柔接住',
      '今天宜看海，宜晚风，宜放空',
      '今天宜慢一点，让好歌陪你走一段',
      '今天宜把心事交给耳机，轻装上阵',
    ];
    return lines[DateTime.now().day % lines.length];
  }

  Widget _sectionTitle(String title, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 15, color: scheme.primary),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _modeRow() {
    return Row(
      children: _modes.map((m) {
        final loading = _loadingKey == m.preference;
        return Expanded(child: _modeCard(m, loading));
      }).toList(),
    );
  }

  Widget _modeCard(_Mode m, bool loading) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    return GestureDetector(
      onTap: () => _pick(
        key: m.preference,
        label: m.name,
        preference: m.preference,
      ),
      child: Container(
        margin: const EdgeInsets.only(right: 10),
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 6),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.20),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [
                    accent.withValues(alpha: 0.30),
                    accent.withValues(alpha: 0.10),
                  ],
                ),
              ),
              child: loading
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: accent),
                    )
                  : Icon(m.icon, color: accent, size: 23),
            ),
            const SizedBox(height: 10),
            Text(
              m.name,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              m.sub,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 按风格漫游：动态使用气泡水Pro 官方 45 场景目录（带封面），
  /// 用 LayoutBuilder 拿「实际可用宽度」三等分，右边界与上方板块严格对齐。
  /// 目录未加载好时回退到写死的 9 个高频场景，避免首屏空白。
  /// 按风格漫游 45 场景：2 列大卡，圆形渐变图标 + 场景名，对齐首页板块。
  Widget _styleGrid() {
    const spacing = 10.0;
    const cols = 3;
    return LayoutBuilder(
      builder: (context, constraints) {
        final colW = (constraints.maxWidth - spacing * (cols - 1)) / cols;
        // 官方 45 场景 + 最前面固定一张「猜你喜欢」（preference 默认推荐）。
        final modes = <BpMode>[
          const BpMode(id: 'guess', name: '猜你喜欢', group: '', cover: ''),
          ..._feedModes,
        ];
        final rows = <Widget>[];
        final count = modes.length;
        for (var i = 0; i < count; i += cols) {
          final row = <Widget>[];
          for (var j = 0; j < cols && i + j < count; j++) {
            if (j > 0) row.add(const SizedBox(width: spacing));
            final m = modes[i + j];
            row.add(SizedBox(width: colW, child: _modeChip(m)));
          }
          rows.add(Row(children: row));
          if (i + cols < count) rows.add(const SizedBox(height: spacing));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        );
      },
    );
  }

  /// 场景图标：按名称关键词匹配语义图标（不依赖加载失败的官方封面）。
  static IconData _iconFor(String name) {
    if (name == '猜你喜欢') return Icons.auto_awesome_rounded;
    if (name.contains('深夜') || name.contains('夜晚') || name.contains('助眠') ||
        name.contains('睡前') || name.contains('躺平')) {
      return Icons.nights_stay_rounded;
    }
    if (name.contains('驾驶') || name.contains('驾车')) return Icons.directions_car_rounded;
    if (name.contains('通勤')) return Icons.directions_subway_rounded;
    if (name.contains('DJ') || name.contains('电音') || name.contains('嗨')) return Icons.audiotrack_rounded;
    if (name.contains('健身') || name.contains('动感') || name.contains('运动')) return Icons.fitness_center_rounded;
    if (name.contains('洗澡')) return Icons.shower_rounded;
    if (name.contains('Chill') || name.contains('放松')) return Icons.self_improvement_rounded;
    if (name.contains('快乐') || name.contains('好运')) return Icons.sentiment_very_satisfied_rounded;
    if (name.contains('治愈') || name.contains('轻音乐') || name.contains('佛系')) return Icons.spa_rounded;
    if (name.contains('失恋') || name.contains('EMO') || name.contains('伤感')) return Icons.heart_broken_rounded;
    if (name.contains('抖音') || name.contains('热歌')) return Icons.music_note_rounded;
    if (name.contains('粤语')) return Icons.translate_rounded;
    if (name.contains('国风') || name.contains('古典') || name.contains('民谣')) return Icons.piano_rounded;
    if (name.contains('说唱') || name.contains('R&B')) return Icons.mic_none_rounded;
    if (name.contains('游戏') || name.contains('打游戏')) return Icons.sports_esports_rounded;
    if (name.contains('图书馆') || name.contains('专注') || name.contains('专注模式')) return Icons.menu_book_rounded;
    if (name.contains('KTV') || name.contains('情歌') || name.contains('浪漫')) return Icons.mic_rounded;
    if (name.contains('起床') || name.contains('旅行')) return Icons.wb_sunny_rounded;
    if (name.contains('欧美') || name.contains('K-pop') || name.contains('日语')) return Icons.public_rounded;
    if (name.contains('摇滚')) return Icons.audiotrack_rounded;
    if (name.contains('儿歌')) return Icons.child_care_rounded;
    if (name.contains('雨天') || name.contains('海边')) return Icons.water_drop_rounded;
    if (name.contains('乡村')) return Icons.eco_rounded;
    if (name.contains('打扫')) return Icons.cleaning_services_rounded;
    if (name.contains('摸鱼') || name.contains('沉浸')) return Icons.headphones_rounded;
    return Icons.music_note_rounded;
  }

  /// 场景配色：按名称散列到一套柔和色，保证相邻卡颜色不同。
  static Color _colorFor(String name) {
    if (name == '猜你喜欢') return const Color(0xFFFF7BA2);
    const palette = <Color>[
      Color(0xFFFF7BA2), Color(0xFF8E9CFF), Color(0xFFFFB340), Color(0xFF38C9A0),
      Color(0xFF5AA9FF), Color(0xFF3FC7DE), Color(0xFFA986FF), Color(0xFFFF6BA9),
      Color(0xFF4DD0A7), Color(0xFFFF8A65),
    ];
    var h = 0;
    for (final c in name.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return palette[h % palette.length];
  }

  /// 3 列场景卡：圆形渐变图标 + 场景名，对齐首页圆角/描边/间距。
  Widget _modeChip(BpMode m) {
    final scheme = Theme.of(context).colorScheme;
    final isGuess = m.id == 'guess';
    final loading = _loadingKey == 'scene_${m.id}';
    final c = _colorFor(m.name);
    final icon = _iconFor(m.name);
    return GestureDetector(
      onTap: () => isGuess
          ? _pick(key: 'scene_guess', label: m.name)
          : _pick(key: 'scene_${m.id}', label: m.name, scene: m.id),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.035),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.22)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [c.withValues(alpha: 0.28), c.withValues(alpha: 0.10)],
                ),
              ),
              child: loading
                  ? Padding(
                      padding: const EdgeInsets.all(13),
                      child: CircularProgressIndicator(strokeWidth: 2, color: c),
                    )
                  : Icon(icon, color: c, size: 24),
            ),
            const SizedBox(height: 9),
            Text(
              m.name,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

}

class _Mode {
  const _Mode(this.name, this.preference, this.icon, this.sub);
  final String name;
  final String preference;
  final IconData icon;
  final String sub;
}

class _Scene {
  const _Scene(this.name, this.scene, this.icon, this.color);
  final String name;
  final String? scene;
  final IconData icon;
  final int color;
}
