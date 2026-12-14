import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../services/library_store.dart';

/// 长按歌曲 → 「加入歌单」。
///
/// 云播推荐（首页小卡 / 完整列表）、每日推荐等「只读」列表都用这一份，
/// 版式与播放页、我的歌单保持一致（圆角 24 顶部面板 + 歌单名 + 首数）。
///
/// 行为约定：
/// - 还没有任何歌单 → 提示去「我的歌单」新建，不弹空面板；
/// - 这首歌已在目标歌单里 → 提示已存在，不重复写；
/// - 成功 → 追加并给出「已加入 xx」的提示。
Future<void> showAddToSheet(
  BuildContext context, {
  required List<MusicTrack> tracks,
}) async {
  if (tracks.isEmpty) return;
  final library = context.read<LibraryStore>();
  final colors = MiuixTheme.of(context).colors;
  final sheets = library.sheets;
  final messenger = ScaffoldMessenger.of(context);

  if (sheets.isEmpty) {
    messenger.showSnackBar(
      const SnackBar(content: Text('还没有歌单，先去「我的歌单」新建一个')),
    );
    return;
  }

  final multi = tracks.length > 1;
  final picked = await showModalBottomSheet<MusicSheet>(
    context: context,
    backgroundColor: colors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (BuildContext ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
            child: Row(
              children: <Widget>[
                Text(
                  '加入歌单',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    multi
                        ? '已选 ${tracks.length} 首'
                        : (tracks.first.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: <Widget>[
                for (final sheet in sheets)
                  ListTile(
                    leading: Icon(
                      Icons.queue_music_rounded,
                      color: colors.onSurfaceVariantSummary,
                    ),
                    title: Text(
                      '${sheet.title}（${sheet.tracks.length} 首）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 15,
                      ),
                    ),
                    onTap: () => Navigator.of(ctx).pop(sheet),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
  if (picked == null) return;

  final exists = picked.tracks.map((MusicTrack e) => e.uid).toSet();
  final add = tracks
      .where((MusicTrack e) => !exists.contains(e.uid))
      .toList(growable: false);
  if (add.isEmpty) {
    messenger.showSnackBar(
      SnackBar(content: Text('已经在「${picked.title}」里了')),
    );
    return;
  }
  await library.addSheet(
    MusicSheet(
      id: picked.id,
      title: picked.title,
      author: picked.author,
      cover: picked.cover,
      source: picked.source,
      tracks: <MusicTrack>[...picked.tracks, ...add],
    ),
  );
  messenger.showSnackBar(
    SnackBar(content: Text('已加入「${picked.title}」 ${add.length} 首')),
  );
}
