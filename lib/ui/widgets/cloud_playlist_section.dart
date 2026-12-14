import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/cloud_daily_service.dart';
import '../../services/cloud_playlist_service.dart';
import '../pages/cloud_playlist_page.dart';
import '../pages/cloud_music_login_page.dart';
import '../pages/kugou_qr_login_page.dart';
import '../pages/qishui_qr_login_page.dart';
import '../pages/qq_music_login_page.dart';
import 'cloud_daily_section.dart';
import 'track_cover.dart';

/// 首页「我的歌单」：QQ音乐 / 网易云 / 酷狗 / 汽水音乐 四家的个人歌单。
///
/// 版式与「云播推荐」一致：标题 + 英文副标题、等宽平台分段、下方分组横滑卡片。
class CloudPlaylistSection extends StatefulWidget {
  const CloudPlaylistSection({super.key});

  @override
  State<CloudPlaylistSection> createState() => _CloudPlaylistSectionState();
}

class _CloudPlaylistSectionState extends State<CloudPlaylistSection> {
  final CloudPlaylistService _service = CloudPlaylistService.instance;

  CloudDailyProvider _provider = CloudDailyProvider.qq;
  List<CloudPlaylist> _items = const [];
  bool _loading = true;
  bool _logged = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    if (mounted) setState(() => _loading = true);
    final provider = _provider;
    final logged = await CloudDailyService.instance.hasLogin(provider);
    List<CloudPlaylist> items = const [];
    if (logged) {
      items = await _service.fetch(provider, force: force);
    }
    if (!mounted || provider != _provider) return;
    setState(() {
      _logged = logged;
      _items = items;
      _loading = false;
    });
  }

  Future<void> _switch(CloudDailyProvider p) async {
    if (p == _provider) return;
    setState(() {
      _provider = p;
      _items = const [];
      _loading = true;
    });
    await _load();
  }

  Future<void> _login() async {
    final provider = _provider;
    final cloud = provider.cloud;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => switch (provider) {
          CloudDailyProvider.qq => const QqMusicLoginPage(),
          CloudDailyProvider.qishui => const QishuiQrLoginPage(),
          // 酷狗走 App 扫码（web 登录拿的是 web token，歌单 / 日推接口不认）
          CloudDailyProvider.kugou => const KugouQrLoginPage(),
          _ => CloudMusicLoginPage(provider: cloud!),
        },
      ),
    );
    if (ok == true) await _load(force: true);
  }

  void _openPage({CloudPlaylistKind? kind}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CloudPlaylistPage(provider: _provider, kind: kind),
      ),
    );
  }

  List<CloudPlaylist> _of(CloudPlaylistKind kind) =>
      _items.where((e) => e.kind == kind).toList();

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
          child: Row(
            children: <Widget>[
              Text(
                '我的歌单',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'MY PLAYLISTS',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary.withValues(alpha: 0.7),
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _logged ? _openPage : _login,
                child: Row(
                  children: <Widget>[
                    Text(
                      '全部',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: _tabs(colors),
        ),
        const SizedBox(height: 12),
        _body(colors),
        const SizedBox(height: 4),
      ],
    );
  }

  Widget _tabs(MiuixColors colors) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: <Widget>[
        for (final p in CloudDailyProvider.values) ...<Widget>[
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _switch(p),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p == _provider
                      ? cloudDailyBrand(p).withValues(alpha: dark ? 0.22 : 0.13)
                      : colors.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      cloudDailyIcon(p),
                      size: 13,
                      color: p == _provider
                          ? cloudDailyBrand(p)
                          : colors.onSurfaceVariantSummary,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        p.shortLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: p == _provider
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: p == _provider
                              ? cloudDailyBrand(p)
                              : colors.onSurfaceVariantSummary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (p != CloudDailyProvider.values.last) const SizedBox(width: 6),
        ],
      ],
    );
  }

  Widget _body(MiuixColors colors) {
    if (_loading) {
      return const SizedBox(
        height: 132,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (!_logged) return _connect(colors);
    if (_items.isEmpty) {
      final err = _service.lastError;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Container(
          height: 84,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                '${_provider.label}还没有读到歌单，点右上角登录 / 刷新试试',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: colors.onSurfaceVariantSummary,
                ),
              ),
              if (err.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  err,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: colors.onSurfaceVariantSummary.withValues(
                      alpha: 0.7,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    // 创建 / 收藏两栏固定展示（空栏给一句占位），
    // 「添加的歌单」四家平台都不暴露，只有真有数据才出现。
    final groups = <(CloudPlaylistKind, List<CloudPlaylist>)>[
      (CloudPlaylistKind.created, _of(CloudPlaylistKind.created)),
      (CloudPlaylistKind.collected, _of(CloudPlaylistKind.collected)),
      if (_of(CloudPlaylistKind.added).isNotEmpty)
        (CloudPlaylistKind.added, _of(CloudPlaylistKind.added)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var g = 0; g < groups.length; g++) ...<Widget>[
          _groupHeader(colors, groups[g].$1, groups[g].$2.length),
          const SizedBox(height: 8),
          if (groups[g].$2.isEmpty)
            _emptyRow(colors, groups[g].$1)
          else
            _row(colors, groups[g].$1, groups[g].$2),
          if (g != groups.length - 1) const SizedBox(height: 14),
        ],
      ],
    );
  }

  /// 某一组为空时的占位条（保留分组结构，一眼能看出「收藏的歌单」在哪）。
  Widget _emptyRow(MiuixColors colors, CloudPlaylistKind kind) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Container(
        height: 46,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          kind == CloudPlaylistKind.collected
              ? '还没有收藏的歌单'
              : '还没有创建的歌单',
          style: TextStyle(
            fontSize: 12,
            color: colors.onSurfaceVariantSummary.withValues(alpha: 0.9),
          ),
        ),
      ),
    );
  }

  Widget _groupHeader(
    MiuixColors colors,
    CloudPlaylistKind kind,
    int count,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: cloudDailyBrand(_provider).withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 7),
          Text(
            kind.label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary,
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openPage(kind: kind),
            child: Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    MiuixColors colors,
    CloudPlaylistKind kind,
    List<CloudPlaylist> items,
  ) {
    const double cardWidth = 100;
    return SizedBox(
      height: 142,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (BuildContext context, int i) => SizedBox(
          width: cardWidth,
          child: _card(colors, items[i]),
        ),
      ),
    );
  }

  Widget _card(MiuixColors colors, CloudPlaylist pl) {
    final brand = cloudDailyBrand(pl.provider);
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
          Container(
            width: 100,
            height: 100,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  Color.lerp(brand, Colors.white, 0.80)!,
                  Color.lerp(brand, Colors.black, 0.06)!,
                ],
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (pl.cover.isNotEmpty)
                  TrackCover(url: pl.cover, size: 100, radius: 16)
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
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          Icons.play_arrow_rounded,
                          size: 11,
                          color: Colors.white,
                        ),
                        Text(
                          '${pl.count}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            pl.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _connect(MiuixColors colors) {
    final brand = cloudDailyBrand(_provider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _login,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: brand.withValues(alpha: 0.14),
                ),
                child: Icon(cloudDailyIcon(_provider), size: 20, color: brand),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '连接${_provider.label}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '读取你创建、收藏、添加的歌单',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: brand,
                  borderRadius: BorderRadius.circular(17),
                ),
                child: const Text(
                  '去登录',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
