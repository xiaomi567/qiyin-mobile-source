import 'package:flutter/material.dart';

import '../../platform/app_form.dart';

/// 设置类页面统一背景：浅色浅白，深色保持墨绿。
///
/// TV 返回透明：整屏蓝色渐变由 `TvShell` 铺底，页面自己再刷一层不透明色
/// 会把渐变和辉光全部盖住（之前 TV 上就是一块死黑）。
Color settingsPageBackground(BuildContext context) {
  // TV / 车机由外壳自己铺蓝色渐变底，页面底透明才能透出来。
  if (DeviceForm.current == AppForm.tv ||
      DeviceForm.current == AppForm.car) {
    return Colors.transparent;
  }
  // 手机 / 平板 / 桌面：直接吃 MaterialApp 算好的「封面取色底」，
  // 不再写死 #FAFAFA / #0F1712——那两只是主题没取色时的样子。
  return Theme.of(context).scaffoldBackgroundColor;
}
