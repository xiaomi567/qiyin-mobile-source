import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../theme/tv_theme.dart';
import '../widgets/track_cover.dart';
import 'sheet_page.dart';

/// 车机版「歌单」入口页：大卡片列出所有收藏的歌单，点进去就是歌单详情。
class CarSheetsPage extends StatelessWidget {
  const CarSheetsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final sheets = library.sheets;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: TvPalette.bgBottom,
      body: TvPalette.backdrop(
        child: SafeArea(
          child: Column(
            children: [
              Container(
                height: 72,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    InkWell(
                      onTap: () => Navigator.of(context).maybePop(),
                      borderRadius: BorderRadius.circular(14),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Icon(
                          Icons.arrow_back_rounded,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '我的歌单',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${sheets.length} 个',
                      style: TextStyle(fontSize: 13, color: TvPalette.textDim),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: sheets.isEmpty
                    ? Center(
                        child: Text(
                          '还没有歌单，在手机上收藏后会自动同步过来',
                          style: TextStyle(
                            fontSize: 16,
                            color: TvPalette.textDim,
                          ),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 300,
                              mainAxisSpacing: 18,
                              crossAxisSpacing: 18,
                              childAspectRatio: 0.86,
                            ),
                        itemCount: sheets.length,
                        itemBuilder: (context, i) {
                          final s = sheets[i];
                          return _SheetCard(sheet: s);
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetCard extends StatelessWidget {
  const _SheetCard({required this.sheet});

  final MusicSheet sheet;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cover = sheet.tracks.isNotEmpty ? sheet.tracks.first.cover : '';
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => SheetPage(sheet: sheet)),
        );
      },
      onLongPress: () {
        final list = sheet.tracks;
        if (list.isEmpty) return;
        context.read<PlayerService>().playTrack(list.first, queue: list);
      },
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: TvPalette.line.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Center(
                child: TrackCover(url: cover, size: 150, radius: 16),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              sheet.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${sheet.tracks.length} 首 · 长按直接播放',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: TvPalette.textDim),
            ),
          ],
        ),
      ),
    );
  }
}
