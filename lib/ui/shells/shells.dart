import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../platform/adaptive.dart';
import '../../services/settings_store.dart';
import '../pages/car_player_page.dart';
import '../pages/ranks_page.dart';
import '../pages/qishui_library_page.dart';
import '../theme/tv_theme.dart';
import '../widgets/car_actions.dart';
import '../widgets/page_bg.dart';
import 'nav_spec.dart';
import 'now_playing.dart';
import 'shell_chrome.dart';

export 'pad_shell.dart';
export 'tv_shell.dart';

/// 桌面外壳：顶部标题栏 + 侧栏 + 底栏播放器，鼠标/键盘优先。
class DesktopShell extends StatelessWidget {
  const DesktopShell({
    super.key,
    required this.pages,
    required this.index,
    required this.onSelect,
    required this.showMini,
    required this.title,
    this.actions,
  });

  final List<Widget> pages;
  final int index;
  final ValueChanged<int> onSelect;
  final bool showMini;
  final String title;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final a = Adaptive.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bg = settingsPageBackground(context);
    final wide = a.verticalDock;

    return Scaffold(
      backgroundColor: bg,
      body: Column(
        children: [
          Container(
            height: 46,
            padding: const EdgeInsets.only(left: 16, right: 12),
            decoration: BoxDecoration(
              color: scheme.surface.withValues(alpha: 0.5),
              border: Border(
                bottom: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.3),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.graphic_eq_rounded, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 18),
                if (!wide)
                  for (var i = 0; i < kNavSpecs.length; i++)
                    _HeaderTab(
                      label: kNavSpecs[i].label,
                      active: index == i,
                      onTap: () => onSelect(i),
                    ),
                const Spacer(),
                if (actions != null) ...actions!,
                const SizedBox(width: 8),
                Text(
                  '空格 播放/暂停 · Ctrl+←/→ 切歌',
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                if (wide)
                  NavRail(
                    index: index,
                    onSelect: onSelect,
                    width: a.railWidth,
                    iconSize: 20,
                    labelSize: 13,
                    showBrand: true,
                    brand: '栖音音乐',
                  ),
                Expanded(
                  child: Material(
                    type: MaterialType.transparency,
                    child: AdaptivePage(
                      child: IndexedStack(index: index, children: pages),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showMini) NowPlayingBar(height: 76),
        ],
      ),
    );
  }
}

class _HeaderTab extends StatelessWidget {
  const _HeaderTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
            fontWeight: active ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

/// 车机外壳：主题蓝、大卡片、大按钮，两种导航布局可选。
///
/// 布局：
/// - `顶栏`（默认）：顶部 3 个大页签 + 内容 + 常驻播放条，最省纵向空间；
/// - `侧栏`：左侧 132dp 竖栏 + 内容，屏幕很宽（≥1280）的车机更好按，
///   和 TV / 平板的大屏版式保持一致。
/// 右上角固定三颗按钮：布局切换、回桌面（保持播放）、退出（双击确认）。
class CarShell extends StatelessWidget {
  const CarShell({
    super.key,
    required this.pages,
    required this.index,
    required this.onSelect,
    required this.showMini,
  });

  /// 车机页面：长度固定 3，顺序与 [tabIndexes] 对应。
  final List<Widget> pages;

  /// 0 首页 / 1 音乐库 / 2 设置
  final int index;
  final ValueChanged<int> onSelect;
  final bool showMini;

  /// 映射到全局页签下标：首页 0、音乐库 2、设置 3。
  static const List<int> tabIndexes = <int>[0, 2, 3];

  static const List<String> _labels = <String>['首页', '音乐库', '设置'];
  static const List<IconData> _icons = <IconData>[
    Icons.dashboard_rounded,
    Icons.library_music_rounded,
    Icons.tune_rounded,
  ];

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    // 竖屏车机（窄边 < 700）自动走侧栏：顶部横排三个页签 + 五个按钮会挤爆，
    // 侧栏 + 品牌标更稳，也让竖屏内容区留出完整宽度。
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final rail = settings.carLayout == 1 || narrow;

    return Scaffold(
      backgroundColor: TvPalette.bgBottom,
      body: TvPalette.backdrop(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _CarHeader(rail: rail, index: index, onSelect: onSelect),
              Expanded(
                child: Row(
                  children: [
                    if (rail) _CarRail(index: index, onSelect: onSelect),
                    Expanded(
                      child: Material(
                        type: MaterialType.transparency,
                        child: IndexedStack(
                          index: index.clamp(0, pages.length - 1),
                          children: pages,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              CarControlBar(
                onExpand: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CarPlayerPage()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 顶部栏：左侧是页签（顶栏布局）或品牌（侧栏布局），右侧固定三颗按钮。
class _CarHeader extends StatelessWidget {
  const _CarHeader({
    required this.rail,
    required this.index,
    required this.onSelect,
  });

  final bool rail;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return Container(
      height: 72,
      padding: EdgeInsets.symmetric(horizontal: narrow ? 12 : 20),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: TvPalette.line.withValues(alpha: 0.55),
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          if (rail)
            const _CarBrand()
          else
            for (var i = 0; i < CarShell._labels.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: _CarTab(
                  icon: CarShell._icons[i],
                  label: CarShell._labels[i],
                  active: index == i,
                  onTap: () => onSelect(i),
                ),
              ),
          const Spacer(),
          // 汽水 / 音乐榜单：与手机版同一入口（汽水页、搜索页里的榜单页）。
          CarPill(
            icon: Icons.explore_rounded,
            label: '汽水',
            compact: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const QishuiLibraryPage()),
            ),
          ),
          const SizedBox(width: 10),
          CarPill(
            icon: Icons.leaderboard_rounded,
            label: '音乐榜单',
            compact: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const RanksPage()),
            ),
          ),
          if (!narrow) ...[
            const SizedBox(width: 10),
            _LayoutToggle(rail: rail),
          ],
          const SizedBox(width: 10),
          const CarDeskButton(),
          const SizedBox(width: 10),
          const CarExitButton(),
        ],
      ),
    );
  }
}

class _CarBrand extends StatelessWidget {
  const _CarBrand();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            gradient: TvPalette.primaryGradient,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.graphic_eq_rounded,
            size: 22,
            color: Color(0xFF04122A),
          ),
        ),
        const SizedBox(width: 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '栖音音乐',
              style: TextStyle(
                fontSize: 19,
                height: 1.1,
                fontWeight: FontWeight.w800,
                color: TvPalette.text,
              ),
            ),
            Text(
              '车机版',
              style: TextStyle(fontSize: 11.5, color: TvPalette.textDim),
            ),
          ],
        ),
      ],
    );
  }
}

/// 顶栏大页签：高 50、圆角 16，行驶中也能一眼点中。
class _CarTab extends StatelessWidget {
  const _CarTab({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: 50,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        decoration: BoxDecoration(
          color: active ? scheme.primary : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: active
                ? scheme.primary
                : TvPalette.line.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 22,
              color: active ? scheme.onPrimary : TvPalette.textDim,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: active ? scheme.onPrimary : TvPalette.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左侧竖栏（侧栏布局）：宽 132，图标 28 + 文字 17，竖排在左侧更好按。
class _CarRail extends StatelessWidget {
  const _CarRail({required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 132,
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      decoration: BoxDecoration(
        gradient: TvPalette.railGradient,
        border: Border(
          right: BorderSide(color: TvPalette.line.withValues(alpha: 0.55)),
        ),
      ),
      child: Column(
        children: [
          for (var i = 0; i < CarShell._labels.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                onTap: () => onSelect(i),
                borderRadius: BorderRadius.circular(18),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 84,
                  decoration: BoxDecoration(
                    gradient: index == i ? TvPalette.primaryGradient : null,
                    color: index == i
                        ? null
                        : Colors.white.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: index == i
                          ? Colors.transparent
                          : TvPalette.line.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        CarShell._icons[i],
                        size: 28,
                        color: index == i
                            ? const Color(0xFF04122A)
                            : TvPalette.textDim,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        CarShell._labels[i],
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: index == i
                              ? const Color(0xFF04122A)
                              : TvPalette.text,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const Spacer(),
          Text(
            '安全驾驶\n少动手',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              height: 1.5,
              color: TvPalette.textDim.withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// 布局切换：顶栏 ⇄ 侧栏，选择写进设置，下次启动保持。
class _LayoutToggle extends StatelessWidget {
  const _LayoutToggle({required this.rail});

  final bool rail;

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsStore>();
    return CarPill(
      icon: rail ? Icons.view_sidebar_rounded : Icons.view_agenda_outlined,
      label: rail ? '侧栏布局' : '顶栏布局',
      onTap: () {
        settings.setCarLayout(rail ? 0 : 1);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(rail ? '已切换为顶栏布局' : '已切换为侧栏布局'),
              duration: const Duration(seconds: 2),
            ),
          );
      },
    );
  }
}
