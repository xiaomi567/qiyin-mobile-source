import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/music_quality.dart';
import '../../models/music_track.dart';
import '../../services/local_music_service.dart';
import '../widgets/quality_badge.dart';
import '../widgets/track_cover.dart';

/// 长按本地歌曲弹出的操作面板（样式对齐截图：歌曲卡 + 操作列表）。
class SongActionsSheet extends StatelessWidget {
  const SongActionsSheet({
    super.key,
    required this.song,
    required this.cover,
    required this.onAddToSheet,
    required this.onPlayNext,
    required this.onArtist,
    required this.onAlbum,
    required this.onSelect,
    this.onInfo,
    this.onDelete,
  });

  final LocalSong song;
  final String? cover;
  final VoidCallback onAddToSheet;
  final VoidCallback onPlayNext;
  final VoidCallback onArtist;
  final VoidCallback onAlbum;
  final VoidCallback onSelect;

  /// 「歌曲信息」：为空时面板内部自己弹详情
  final VoidCallback? onInfo;

  /// 「删除歌曲」：本地文件会被删掉，需调用方负责确认弹窗
  final VoidCallback? onDelete;

  static const Color _blue = Color(0xFF2E7BF6);
  static const Color _indigo = Color(0xFF5B6BFF);
  static const Color _amber = Color(0xFFF5B93C);
  static const Color _red = Color(0xFFF2545B);

  Future<void> _share(ScaffoldMessengerState messenger) async {
    final path = song.path;
    try {
      if (path.isNotEmpty && await File(path).exists()) {
        await SharePlus.instance.share(
          ShareParams(files: <XFile>[XFile(path)], subject: song.title),
        );
        return;
      }
    } catch (_) {}
    messenger.showSnackBar(
      const SnackBar(content: Text('这首没有可分享的本地文件')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final subtitle = <String>[
      if (song.artist.isNotEmpty) song.artist,
      if (song.album.isNotEmpty) song.album,
    ].join(' - ');

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        14,
        16,
        14,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ---------- 歌曲卡 ----------
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.035),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                TrackCover(url: cover, size: 62, radius: 12),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Row(
                        children: [
                          Transform.translate(
                            offset: const Offset(-5, 0),
                            child: QualityBadge(quality: song.quality),
                          ),
                          Expanded(
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.onSurfaceVariantSummary,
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
          const SizedBox(height: 12),

          // ---------- 操作列表 ----------
          Container(
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.035),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                _row(
                  context,
                  icon: Icons.add_rounded,
                  color: _blue,
                  label: '添加到歌单',
                  onTap: () {
                    Navigator.of(context).pop();
                    onAddToSheet();
                  },
                ),
                _row(
                  context,
                  icon: Icons.playlist_add_rounded,
                  color: _blue,
                  label: '下一首播放',
                  onTap: () {
                    Navigator.of(context).pop();
                    onPlayNext();
                  },
                ),
                _row(
                  context,
                  icon: Icons.share_rounded,
                  color: _indigo,
                  label: '分享',
                  onTap: () {
                    final messenger = ScaffoldMessenger.of(context);
                    Navigator.of(context).pop();
                    _share(messenger);
                  },
                ),
                if (song.artist.isNotEmpty)
                  _row(
                    context,
                    icon: Icons.mic_rounded,
                    color: _amber,
                    label: '艺术家：${song.artist}',
                    onTap: () {
                      Navigator.of(context).pop();
                      onArtist();
                    },
                  ),
                if (song.album.isNotEmpty)
                  _row(
                    context,
                    icon: Icons.album_rounded,
                    color: _red,
                    label: '专辑：${song.album}',
                    onTap: () {
                      Navigator.of(context).pop();
                      onAlbum();
                    },
                  ),
                _row(
                  context,
                  icon: Icons.info_outline_rounded,
                  color: const Color(0xFF4C9A6A),
                  label: '歌曲信息',
                  onTap: () {
                    final cb = onInfo;
                    if (cb != null) {
                      Navigator.of(context).pop();
                      cb();
                      return;
                    }
                    showSongInfoSheet(context, song: song, cover: cover);
                  },
                ),
                if (onDelete != null)
                  _row(
                    context,
                    icon: Icons.delete_outline_rounded,
                    color: _red,
                    label: '删除歌曲',
                    onTap: () {
                      Navigator.of(context).pop();
                      onDelete!();
                    },
                  ),
                _row(
                  context,
                  icon: Icons.checklist_rounded,
                  color: colors.onSurfaceVariantSummary,
                  label: '多选',
                  onTap: () {
                    Navigator.of(context).pop();
                    onSelect();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 15, 16, 15),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              child: Icon(icon, size: 23, color: color),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w500,
                  color: colors.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 打开面板。返回选中的动作由调用方在回调里处理。
Future<void> showSongActions(
  BuildContext context, {
  required LocalSong song,
  required String? cover,
  required VoidCallback onAddToSheet,
  required VoidCallback onPlayNext,
  required VoidCallback onArtist,
  required VoidCallback onAlbum,
  required VoidCallback onSelect,
  VoidCallback? onInfo,
  VoidCallback? onDelete,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: Colors.black.withValues(alpha: 0.32),
    builder: (_) => SongActionsSheet(
      song: song,
      cover: cover,
      onAddToSheet: onAddToSheet,
      onPlayNext: onPlayNext,
      onArtist: onArtist,
      onAlbum: onAlbum,
      onSelect: onSelect,
      onInfo: onInfo,
      onDelete: onDelete,
    ),
  );
}

/// 把 LocalSong 转成播放器认识的 track（供「下一首播放」用）。
MusicTrack trackOfLocal(LocalSong s, String? cover) {
  final t = LocalMusicService.instance.toTrack(s);
  return cover == null ? t : t.copyWith(cover: cover);
}

/// 「歌曲信息」详情面板：格式 / 时长 / 码率 / 采样率 / 位深 / 路径。
Future<void> showSongInfoSheet(
  BuildContext context, {
  required LocalSong song,
  String? cover,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: Colors.black.withValues(alpha: 0.32),
    builder: (_) => _SongInfoSheet(song: song, cover: cover),
  );
}

class _SongInfoSheet extends StatelessWidget {
  const _SongInfoSheet({required this.song, required this.cover});

  final LocalSong song;
  final String? cover;

  static String _fmtTime(int seconds) {
    if (seconds <= 0) return '未知';
    final d = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  static String _fmtSize(int bytes) {
    if (bytes <= 0) return '未知';
    const units = <String>['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final ext = song.ext.toUpperCase();
    final rows = <(String, String)>[
      ('格式', ext.isEmpty ? '未知' : ext),
      ('时长', song.durationText),
      ('文件大小', _fmtSize(song.size)),
      ('码率', song.bitrateKbps > 0 ? '${song.bitrateKbps} kbps' : '未知'),
      (
        '采样率',
        song.sampleRate > 0
            ? '${(song.sampleRate / 1000).toStringAsFixed(
                song.sampleRate % 1000 == 0 ? 0 : 1,
              )} kHz'
            : '未知',
      ),
      ('位深', song.bitsPerSample > 0 ? '${song.bitsPerSample} bit' : '未知'),
      ('音质', song.quality.label.isEmpty ? '标准' : song.quality.label),
      ('播放次数', '${song.playCount} 次'),
      if (song.album.isNotEmpty) ('专辑', song.album),
      if (song.artist.isNotEmpty) ('艺术家', song.artist),
      ('添加时间', _fmtTime(song.addedAt)),
      ('文件位置', song.path.isEmpty ? song.uri : song.path),
    ];

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        14 + MediaQuery.paddingOf(context).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                TrackCover(url: cover, size: 52, radius: 11),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        song.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Flexible(
              child: SingleChildScrollView(
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.035),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 4,
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < rows.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 0.6,
                            thickness: 0.6,
                            color: colors.dividerLine.withValues(alpha: 0.5),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 74,
                                child: Text(
                                  rows[i].$1,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.onSurfaceVariantSummary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: SelectableText(
                                  rows[i].$2,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    height: 1.4,
                                    fontWeight: FontWeight.w500,
                                    color: colors.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () async {
                final text = '${song.title} - ${song.artist}\n'
                    '格式：${ext.isEmpty ? '未知' : ext}\n'
                    '时长：${song.durationText}\n'
                    '码率：${song.bitrateKbps} kbps\n'
                    '路径：${song.path.isEmpty ? song.uri : song.path}';
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('歌曲信息已复制')),
                  );
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('复制信息', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }
}
