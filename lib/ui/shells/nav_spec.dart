import 'package:flutter/material.dart';

/// 导航项定义：手机底部栏、平板/桌面侧栏、TV 大图标栏共用。
class NavSpec {
  const NavSpec({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.shortLabel,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String shortLabel;
}

const List<NavSpec> kNavSpecs = <NavSpec>[
  NavSpec(
    icon: Icons.explore_outlined,
    activeIcon: Icons.explore_rounded,
    label: '发现',
    shortLabel: '发现',
  ),
  NavSpec(
    icon: Icons.audiotrack_outlined,
    activeIcon: Icons.audiotrack_rounded,
    label: '本地音乐',
    shortLabel: '本地',
  ),
  NavSpec(
    icon: Icons.library_music_outlined,
    activeIcon: Icons.library_music_rounded,
    label: '音乐库',
    shortLabel: '音乐库',
  ),
  NavSpec(
    icon: Icons.tune_rounded,
    activeIcon: Icons.tune_rounded,
    label: '设置',
    shortLabel: '设置',
  ),
];
