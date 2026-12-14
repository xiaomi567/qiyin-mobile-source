import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../platform/app_form.dart';
import '../../platform/focus_kit.dart';
import 'track_cover.dart';
import 'cyshine.dart';

class SongTile extends StatelessWidget {
  const SongTile({
    super.key,
    required this.track,
    this.onTap,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.onFavorite,
    this.favorite = false,
    this.isCurrent = false,
    this.isLoading = false,
    this.showSource = true,
    this.trailing,
    this.glass = false,
  });

  final MusicTrack track;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 多选模式：左侧显示勾选圈（歌单 / 搜索结果批量下载用）。
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onFavorite;
  final bool favorite;
  final bool isCurrent;
  final bool isLoading;
  final bool showSource;
  final Widget? trailing;

  /// 手机版音乐库：把整行包成 CyShine 玻璃卡片（其他形态保持原列表行）。
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;

    final body = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: onLongPress,
      child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: glass ? 12 : 18,
        vertical: 8,
      ),
      child: Row(
        children: [
          if (selectionMode) ...[
            Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: selected ? colors.primary : colors.outline,
            ),
            const SizedBox(width: 10),
          ],
          Stack(
            alignment: Alignment.center,
            children: [
              TrackCover(url: track.cover, size: 52, radius: 14),
              if (isLoading)
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: MiuixText(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MiuixTheme.of(context).textStyles.body1,
                        color: isCurrent ? colors.primary : colors.onSurface,
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 15,
                        color: colors.primary,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                MiuixText(
                  showSource
                      ? '${track.artist.isEmpty ? "未知歌手" : track.artist} · ${_sourceLabel(context, track)}'
                      : track.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MiuixTheme.of(context).textStyles.footnote2,
                  color: colors.onSurfaceVariantSummary,
                ),
              ],
            ),
          ),
          if (onFavorite != null)
            MiuixIconButton(
              onPressed: onFavorite,
              child: Icon(
                favorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                size: 20,
                color: favorite ? colors.error : colors.onSurfaceVariantActions,
              ),
            ),
          if (trailing != null) trailing!,
        ],
      ),
      ),
    );

    // TV / 桌面：列表项必须能被方向键选中（InkWell 的焦点环在电视上几乎看不见）
    final Widget tile;
    if (DeviceForm.usesFocusNav) {
      tile = TvFocusable(
        onTap: onTap,
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: body,
      );
    } else {
      tile = InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: body,
      );
    }
    if (!glass) return tile;
    // 手机版音乐库：玻璃卡片包裹，行与行之间留出卡片间距。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: CsSurface(radius: Cs.rCard, child: tile),
    );
  }

  /// 曲目所属音源名：交给插件管理器统一解析。
  ///
  /// 以前这里是一张写死的短名表（wy→小云、sd→汽水），导入的插件曲目
  /// source 是 custom1 / lx2:wy 这类 id，既查不到表、又会被错叫成
  /// 「小云」，导入歌单和播放页看着就是「音源识别错」。现在按曲目实际
  /// 归属的插件取它自己声明的音源名，没有插件时再退回平台中文名。
  String _sourceLabel(BuildContext context, MusicTrack track) {
    try {
      return context.read<PluginManager>().trackSourceName(track);
    } catch (_) {
      return track.source;
    }
  }
}
