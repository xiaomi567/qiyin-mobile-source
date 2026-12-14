import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/music_sheet.dart';
import '../../services/lx_sheet_io.dart';

/// 把歌单导出成洛雪（LX Music）能直接导入的 `.lxmc` 文件。
///
/// 落盘走缓存目录（系统 FileProvider 覆盖的路径，小米 / HyperOS 也能分享），
/// 再拉起系统分享面板让用户存到文件 / 微信 / 网盘，和备份导出一致。
Future<void> exportSheetAsLxmc(BuildContext context, MusicSheet sheet) async {
  await _shareLxmc(
    context,
    fileName: 'lx_list_part_${_safe(sheet.title)}.lxmc',
    content: LxSheetCodec.encodeSheetBytes(sheet),
    subject: '洛雪歌单 · ${sheet.title}',
    tip: '已生成「${sheet.title}」的 lxmc 歌单（${sheet.count} 首）',
  );
}

/// 把「我的歌单」里的全部歌单导出成一个洛雪歌单集（`playList_v2`）。
Future<void> exportSheetsAsLxmc(
  BuildContext context,
  List<MusicSheet> sheets,
) async {
  if (sheets.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('还没有歌单可以导出')));
    return;
  }
  final total = sheets.fold<int>(0, (sum, sheet) => sum + sheet.count);
  await _shareLxmc(
    context,
    fileName: 'lx_list.lxmc',
    content: LxSheetCodec.encodeSheetsBytes(sheets),
    subject: '洛雪歌单集 · ${sheets.length} 个歌单',
    tip: '已生成歌单集（${sheets.length} 个歌单 / $total 首）',
  );
}

Future<void> _shareLxmc(
  BuildContext context, {
  required String fileName,
  required List<int> content,
  required String subject,
  required String tip,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final Directory dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(content, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[XFile(file.path)],
        subject: subject,
        title: subject,
        text: '$subject（lxmc 格式，可在洛雪音乐里导入）',
      ),
    );
    messenger.showSnackBar(SnackBar(content: Text(tip)));
  } catch (e) {
    // 分享通道不可用时至少把文件留着，并告诉用户路径
    debugPrint('导出 lxmc 失败：$e');
    messenger.showSnackBar(SnackBar(content: Text('导出失败：$e')));
  }
}

String _safe(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_').trim();
  if (cleaned.isEmpty) return 'sheet';
  return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
}
