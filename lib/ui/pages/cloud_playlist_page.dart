import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../services/cloud_daily_service.dart';
import '../../services/cloud_playlist_service.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/qishui_car.dart';
import '../widgets/cloud_daily_section.dart';
import '../widgets/song_tile.dart';
import '../widgets/track_cover.dart';
import 'player_page.dart';

/// 「我的歌单」完整列表：按 创建 / 收藏 / 添加 分组展示某一家的歌单。
class CloudPlaylistPage extends StatefulWidget {
  const CloudPlaylistPage({super.key, required this.provider, this.kind});

  final CloudDailyProvider provider;

  /// 只看某一组（从分组标题的箭头进来），null 表示全部。
  final CloudPlaylistKind? kind;

  @override
  State<CloudPlaylistPage> createState() => _CloudPlaylistPageState();
}

class _CloudPlaylistPageState extends State<CloudPlaylistPage> {
  final CloudPlaylistService _service = CloudPlaylistService.instance;

  List<CloudPlaylist> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    setState(() => _loading = true);
    final all = await _service.fetch(widget.provider, force: force);
    if (!mounted) return;
    setState(() {
      _items = widget.kind == null
          ? all
          : all.where((e) => e.kind == widget.kind).toList();
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = cloudDailyBrand(widget.provider);
    final title = widget.kind == null
        ? '${widget.provider.label} · 我的歌单'
        : '${widget.provider.label} · ${widget.kind!.label}';
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          title,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        iconTheme: IconThemeData(color: colors.onSurface),
        actions: <Widget>[
          IconButton(
            onPressed: _loading ? null : () => _load(force: true),
            icon: Icon(Icons.refresh_rounded, color: colors.onSurface),
            tooltip: '刷新',
          ),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: brand))
          : _items.isEmpty
          ? _empty(colors, brand)
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 150),
              children: <Widget>[
                // 创建 / 收藏两栏固定出现（空栏给占位）；
                // 「添加的歌单」只有真有数据才出现。
                for (final kind in (widget.kind != null
                    ? <CloudPlaylistKind>[widget.kind!]
                    : <CloudPlaylistKind>[
                        CloudPlaylistKind.created,
                        CloudPlaylistKind.collected,
                        if (_items.any(
                          (e) => e.kind == CloudPlaylistKind.added,
                        ))
                          CloudPlaylistKind.added,
                      ])) ...<Widget>[
                    _groupTitle(
                      colors,
                      brand,
                      kind.label,
                      _items.where((e) => e.kind == kind).length,
                    ),
                    const SizedBox(height: 10),
                    if (_items.every((e) => e.kind != kind))
                      Container(
                        height: 54,
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest.withValues(
                            alpha: 0.35,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          kind == CloudPlaylistKind.collected
                              ? '这个账号还没有收藏的歌单'
                              : '这个账号还没有创建的歌单',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      )
                    else
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 3,
                              mainAxisSpacing: 14,
                              crossAxisSpacing: 12,
                              childAspectRatio: 0.74,
                            ),
                        itemCount: _items.where((e) => e.kind == kind).length,
                        itemBuilder: (BuildContext ctx, int i) {
                          final list = _items
                              .where((e) => e.kind == kind)
                              .toList();
                          return _tile(colors, brand, list[i]);
                        },
                      ),
                    const SizedBox(height: 18),
                  ],
              ],
            ),
    );
  }

  Widget _groupTitle(
    MiuixColors colors,
    Color brand,
    String text,
    int count,
  ) {
    return Row(
      children: <Widget>[
        Container(
          width: 3,
          height: 13,
          decoration: BoxDecoration(
            color: brand,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w800,
            color: colors.onSurface,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$count',
          style: TextStyle(
            fontSize: 12,
            color: colors.onSurfaceVariantSummary,
          ),
        ),
      ],
    );
  }

  Widget _tile(MiuixColors colors, Color brand, CloudPlaylist pl) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CloudPlaylistTracksPage(playlist: pl),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AspectRatio(
            aspectRatio: 1,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    Color.lerp(brand, Colors.white, 0.78)!,
                    Color.lerp(brand, Colors.black, 0.06)!,
                  ],
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (pl.cover.isNotEmpty)
                    TrackCover(url: pl.cover, size: 120, radius: 16)
                  else
                    Center(
                      child: Icon(
                        Icons.queue_music_rounded,
                        size: 26,
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.42),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${pl.count}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            pl.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(MiuixColors colors, Color brand) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.queue_music_rounded, size: 42, color: brand),
            const SizedBox(height: 12),
            Text(
              '没有读到歌单\n确认已登录${widget.provider.label}，再点右上角刷新',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 某一张歌单的曲目列表。
class CloudPlaylistTracksPage extends StatefulWidget {
  const CloudPlaylistTracksPage({super.key, required this.playlist});

  final CloudPlaylist playlist;

  @override
  State<CloudPlaylistTracksPage> createState() =>
      _CloudPlaylistTracksPageState();
}

class _CloudPlaylistTracksPageState extends State<CloudPlaylistTracksPage> {
  final CloudPlaylistService _service = CloudPlaylistService.instance;

  List<MusicTrack> _tracks = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _emptyReason = '';

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await _service.tracks(widget.playlist);
    // 抖音（汽水）歌单：曲目 id 往往不是音轨 id（视频条目），
    // 取流交给播放器那条「网关 → 原生直链 → 插件」三层链路，
    // 这里只补 musicInfo，不动 source。
    final fixed = _preferQishuiPlugin(list);
    if (!mounted) return;
    setState(() {
      _tracks = fixed;
      _emptyReason = fixed.isEmpty ? _service.lastTracksError : '';
      _loading = false;
    });
    if (widget.playlist.provider == CloudDailyProvider.qishui) {
      _warmFirstTracks(fixed);
    }
  }

  /// 后台把前几首的直链先拿回来（播放器用的同一个网关）。
  ///
  /// 抖音歌单动辄几百首，用户多半从第一首开始听：先把前 3 首的
  /// `audioInfo` 打进网关缓存（内存 5 分钟），点第一首就是「点下即响」，
  /// 不用现场等一次 200~800ms 的往返。串行 + 只 3 首，几乎不影响列表渲染。
  void _warmFirstTracks(List<MusicTrack> tracks) {
    if (tracks.isEmpty) return;
    final quality = context.read<PlayerService>().quality;
    final gatewayQ = QishuiCar.gatewayQuality(quality);
    unawaited(() async {
      // 让列表先画出来，再去抢网络
      await Future<void>.delayed(const Duration(milliseconds: 700));
      for (final t in tracks.take(3)) {
        try {
          await QishuiCar.instance.audioInfo(t.id, quality: gatewayQ);
        } catch (_) {}
      }
    }());
  }

  /// 补 musicInfo，但**不改 source**。
  ///
  /// 之前这里把 source 直接换成 `sd`，看起来「走了汽水插件」，实际上绕开了
  /// `qishui_car` 那条专用分支 —— 那条分支现在是三层：登录态网关 →
  /// 原生 H5 直链（id 不是 track id 时按歌名换同曲）→ 汽水插件。
  /// 改掉 source 就只剩插件一层，抖音收藏歌单里的视频条目整单取不到流，
  /// 表现就是「列表有歌、点下去没声」。
  List<MusicTrack> _preferQishuiPlugin(List<MusicTrack> list) {
    if (list.isEmpty) return list;
    if (widget.playlist.provider != CloudDailyProvider.qishui) return list;
    return list
        .map(
          (t) => t.copyWith(
            // 插件取流时从 extra 读 musicInfo，补全后脚本的兜底搜索更容易命中
            extra: <String, dynamic>{
              ...t.extra,
              'id': t.id,
              'songId': t.id,
              'name': t.title,
              'singer': t.artist,
              'albumName': t.album,
              if ((t.cover ?? '').isNotEmpty) 'cover': t.cover,
            },
          ),
        )
        .toList();
  }

  void _playAll({int index = 0}) {
    if (_tracks.isEmpty) return;
    context.read<PlayerService>().playTrack(
      _tracks[index],
      queue: _tracks,
    );
    // 点歌直接进播放页：和自己的歌单、搜索结果保持一致的手感。
    Navigator.of(context).push(phonePlayerRoute<void>());
  }

  /// 长按歌曲：加入本地歌单（已在里面的自动跳过）。
  Future<void> _addToSheet(MusicTrack track) async {
    final library = context.read<LibraryStore>();
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('还没有歌单，先去「我的歌单」新建一个')),
      );
      return;
    }
    final colors = MiuixTheme.of(context).colors;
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
                  const Spacer(),
                  Text(
                    track.title,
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
    if (picked == null || !mounted) return;
    final exists = picked.tracks.map((e) => e.uid).toSet();
    if (exists.contains(track.uid)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('这首已经在「${picked.title}」里了')),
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
        tracks: <MusicTrack>[...picked.tracks, track],
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入「${picked.title}」')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = cloudDailyBrand(widget.playlist.provider);
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          widget.playlist.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        iconTheme: IconThemeData(color: colors.onSurface),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: brand))
          : _tracks.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 34),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '这张歌单暂时没有可播放的歌曲',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ),
                    if (_emptyReason.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        _emptyReason,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.5,
                          color: colors.onSurfaceVariantSummary.withValues(
                            alpha: 0.7,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 150),
              itemCount: _tracks.length + 1,
              itemBuilder: (BuildContext context, int index) {
                if (index == 0) return _header(colors, brand);
                final track = _tracks[index - 1];
                return SongTile(
                  track: track,
                  isCurrent: player.current?.uid == track.uid,
                  isLoading:
                      player.isLoading && player.current?.uid == track.uid,
                  favorite: library.isFavorite(track),
                  onFavorite: () => library.toggleFavorite(track),
                  onTap: () => _playAll(index: index - 1),
                  onLongPress: () => _addToSheet(track),
                );
              },
            ),
    );
  }

  Widget _header(MiuixColors colors, Color brand) {
    final pl = widget.playlist;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.lerp(Colors.white, brand, 0.14)!,
            Color.lerp(
              Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF14161A)
                  : const Color(0xFFF4F2ED),
              brand,
              0.06,
            )!,
          ],
        ),
      ),
      child: Row(
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: pl.cover.isEmpty
                ? Container(
                    width: 62,
                    height: 62,
                    color: brand.withValues(alpha: 0.18),
                    child: Icon(
                      Icons.queue_music_rounded,
                      color: brand,
                      size: 26,
                    ),
                  )
                : TrackCover(url: pl.cover, size: 62, radius: 14),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  pl.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${pl.provider.label} · ${pl.kind.label} · ${_tracks.length} 首',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () => _playAll(),
            child: Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: brand,
                borderRadius: BorderRadius.circular(19),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: brand.withValues(alpha: 0.28),
                    blurRadius: 12,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.play_arrow_rounded,
                    size: 17,
                    color: Colors.white,
                  ),
                  SizedBox(width: 2),
                  Text(
                    '播放',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
