import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/cloud_daily_service.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../widgets/add_to_sheet.dart';
import '../widgets/cloud_daily_section.dart';
import '../widgets/song_tile.dart';
import 'player_page.dart';

/// 云播推荐完整歌单：某一家平台今天给你的 30 首。
class CloudDailyPage extends StatefulWidget {
  const CloudDailyPage({super.key, required this.provider});

  final CloudDailyProvider provider;

  @override
  State<CloudDailyPage> createState() => _CloudDailyPageState();
}

class _CloudDailyPageState extends State<CloudDailyPage> {
  final CloudDailyService _service = CloudDailyService.instance;

  List<MusicTrack> _tracks = const [];
  bool _loading = true;
  bool _failed = false;
  bool _logged = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final logged = await _service.hasLogin(widget.provider);
    List<MusicTrack> tracks = const [];
    if (logged) {
      try {
        tracks = await _service.fetchDaily(widget.provider, force: force);
      } catch (_) {
        tracks = const [];
      }
    }
    if (!mounted) return;
    setState(() {
      _logged = logged;
      _tracks = tracks;
      _loading = false;
      _failed = logged && tracks.isEmpty;
    });
    if (force) _toastRefresh();
  }

  /// 手动刷新的结果提示（换了一批 / 没变化 / 失败保留旧结果）。
  void _toastRefresh() {
    final msg = _service.lastRefreshHint;
    if (msg.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 13)),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        ),
      );
  }

  void _playAll() {
    if (_tracks.isEmpty) return;
    context.read<PlayerService>().playTrack(_tracks.first, queue: _tracks);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = cloudDailyBrand(widget.provider);
    final library = context.watch<LibraryStore>();
    final player = context.watch<PlayerService>();

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          '${widget.provider.label} · 每日推荐',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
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
      body: _body(colors, brand, library, player),
    );
  }

  Widget _body(
    MiuixColors colors,
    Color brand,
    LibraryStore library,
    PlayerService player,
  ) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: brand));
    }
    if (!_logged) {
      return _hint(
        colors,
        brand,
        Icons.link_rounded,
        '还没有连接${widget.provider.label}账号\n返回首页点「立即连接」扫码登录即可',
      );
    }
    if (_tracks.isEmpty) {
      return _hint(
        colors,
        brand,
        Icons.cloud_off_rounded,
        _failed ? '今日推荐加载失败，点右上角刷新重试' : '今天暂时没有推荐',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 140),
      itemCount: _tracks.length + 1,
      itemBuilder: (BuildContext context, int index) {
        if (index == 0) return _header(colors, brand, player);
        final track = _tracks[index - 1];
        return SongTile(
          track: track,
          isCurrent: player.current?.uid == track.uid,
          isLoading: player.isLoading && player.current?.uid == track.uid,
          favorite: library.isFavorite(track),
          onFavorite: () => library.toggleFavorite(track),
          onTap: () {
            unawaited(player.playTrack(track, queue: _tracks));
            unawaited(Navigator.of(context).push(playerRoute<void>()));
          },
          // 长按任意一首 → 加入歌单（四家平台的日推都走同一份面板）
          onLongPress: () =>
              showAddToSheet(context, tracks: <MusicTrack>[track]),
        );
      },
    );
  }

  /// 副标题：热歌兜底 / 手动换过一批 / 平台原始日推，三种文案。
  String _headerSubtitle() {
    if (_service.isChart(widget.provider)) {
      return '${widget.provider.label}热歌 · 登录后为专属日推';
    }
    if (_service.isRotated(widget.provider)) {
      return '已换一批 · 可继续刷新 · 每天 0 点整体更新';
    }
    return '按你的口味生成 · 每天 0 点更新';
  }

  Widget _header(MiuixColors colors, Color brand, PlayerService player) {    final playing =
        player.current != null && _tracks.any((e) => e.uid == player.current!.uid);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.lerp(Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF1A1D22)
                : Colors.white, brand, 0.10)!,
            Color.lerp(Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF14161A)
                : const Color(0xFFF4F2ED), brand, 0.05)!,
          ],
        ),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: brand.withValues(alpha: 0.16),
            ),
            child: Icon(cloudDailyIcon(widget.provider), color: brand, size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '每日 30 首',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _headerSubtitle(),
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: _playAll,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: brand,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: brand.withValues(alpha: 0.30),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    playing ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 4),
                  const Text(
                    '播放',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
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

  Widget _hint(
    MiuixColors colors,
    Color brand,
    IconData icon,
    String text,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 42, color: brand.withValues(alpha: 0.8)),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 13,
                height: 1.6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
