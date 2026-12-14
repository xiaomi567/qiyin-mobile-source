import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/cloud_music_service.dart';
import '../../services/player_service.dart';
import 'cloud_music_login_page.dart';
import 'kugou_qr_login_page.dart';
import '../widgets/track_cover.dart';
import 'player_page.dart';

/// 云盘品牌色：网易云红、酷狗蓝。
extension CloudMusicBrand on CloudMusicProvider {
  Color get brand => this == CloudMusicProvider.netease
      ? const Color(0xFFE23B3B)
      : const Color(0xFF2C6BFF);

  Color get brandDeep => this == CloudMusicProvider.netease
      ? const Color(0xFF8E1620)
      : const Color(0xFF123A9E);

  IconData get brandIcon => this == CloudMusicProvider.netease
      ? Icons.cloud_rounded
      : Icons.cloud_queue_rounded;

  String get loginHint => this == CloudMusicProvider.netease
      ? '用网易云 App 扫码，或手机号验证码登录\n登录态只保存在本机'
      : '用酷狗 App 扫码，或手机号验证码登录\n登录态只保存在本机';
}

/// 云盘歌单：酷狗音乐云盘 / 网易云音乐云盘。
class CloudMusicPage extends StatefulWidget {
  const CloudMusicPage({super.key});

  @override
  State<CloudMusicPage> createState() => _CloudMusicPageState();
}

class _CloudMusicPageState extends State<CloudMusicPage> {
  CloudMusicProvider _provider = CloudMusicProvider.netease;
  CloudLibrary? _library;
  bool _loading = false;
  bool _enriching = false;
  bool _needLogin = false;
  String? _error;
  CloudSort _sort = CloudSort.added;
  bool _ascending = false;
  String _busyId = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load(silent: true));
  }

  List<CloudSong> get _songs {
    final list = <CloudSong>[...?_library?.songs];
    int cmp(CloudSong a, CloudSong b) {
      switch (_sort) {
        case CloudSort.added:
          return a.addedAt.compareTo(b.addedAt);
        case CloudSort.title:
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        case CloudSort.artist:
          return a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
        case CloudSort.size:
          return a.sizeBytes.compareTo(b.sizeBytes);
      }
    }

    list.sort((CloudSong a, CloudSong b) => _ascending ? cmp(a, b) : cmp(b, a));
    return list;
  }

  Future<void> _load({bool silent = false, bool force = false}) async {
    if (_loading && !force) return;
    final ck = await CloudMusicService.instance.cookie(_provider);
    if (!mounted) return;
    if (ck.isEmpty) {
      setState(() {
        _needLogin = true;
        _library = null;
        _error = null;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _needLogin = false;
      if (!silent) _error = null;
    });
    final provider = _provider;
    try {
      final lib = await CloudMusicService.instance
          .load(provider)
          .timeout(const Duration(seconds: 45));
      if (!mounted || _provider != provider) return;
      setState(() {
        _library = lib;
        _error =
            lib.songs.isEmpty ? '云盘里还没有歌曲，先去 ${provider.label} 上传几首吧' : null;
      });
      // 列表先给用户看到，歌名/歌手/封面在后台慢慢补
      unawaited(_enrich(lib));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 后台补全歌名 / 歌手 / 封面，完成后静默替换列表。
  Future<void> _enrich(CloudLibrary lib) async {
    if (lib.provider != CloudMusicProvider.kugou || lib.songs.isEmpty) return;
    final needs = lib.songs.any((CloudSong s) =>
        s.title == '未命名' || s.artist.isEmpty || s.cover == null);
    if (!needs) return;
    if (mounted) setState(() => _enriching = true);
    try {
      final rich = await CloudMusicService.instance
          .enrich(lib)
          .timeout(const Duration(seconds: 60));
      if (!mounted || _library?.provider != lib.provider) return;
      if (identical(rich, lib)) return;
      setState(() => _library = rich);
    } catch (_) {
      // 补全失败不影响列表本身
    } finally {
      if (mounted) setState(() => _enriching = false);
    }
  }

  Future<void> _switch(CloudMusicProvider provider) async {
    if (_provider == provider) return;
    setState(() {
      _provider = provider;
      _library = null;
      _error = null;
      _needLogin = false;
    });
    await _load();
  }

  /// 打开官方网页登录（同时支持扫码 + 手机验证码）。
  Future<void> _openLoginPage() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => _provider == CloudMusicProvider.kugou
            ? const KugouQrLoginPage()
            : CloudMusicLoginPage(provider: _provider),
      ),
    );
    if (ok == true) await _load(force: true);
  }

  Future<void> _login() async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CloudLoginSheet(provider: _provider),
    );
    if (ok == true) await _load();
  }

  Future<void> _logout() async {
    await CloudMusicService.instance.clearCookie(_provider);
    if (!mounted) return;
    setState(() {
      _needLogin = true;
      _library = null;
    });
  }

  Future<void> _play(CloudSong song) async {
    if (_busyId.isNotEmpty) return;
    final player = context.read<PlayerService>();
    final lib = _library;
    if (lib == null) return;
    setState(() => _busyId = song.id);
    try {
      final url = await CloudMusicService.instance.directUrl(_provider, song);
      if (url == null || url.isEmpty) {
        throw const CloudMusicException('这首歌暂时取不到播放地址，换一首试试');
      }
      final tracks = _songs
          .map(
            (CloudSong s) => _trackOf(
              s,
              directUrl: s.id == song.id ? url : null,
            ),
          )
          .toList();
      final index = tracks.indexWhere((MusicTrack t) => t.id == song.id);
      await player.playTrack(tracks[index < 0 ? 0 : index], queue: tracks);
      if (!mounted) return;
      unawaited(
        Navigator.of(context).push(
          playerRoute<void>(),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e'), behavior: SnackBarBehavior.floating),
      );
    } finally {
      if (mounted) setState(() => _busyId = '');
    }
  }

  /// 从原始返回里取一个字段（云盘取链要用到 album_audio_id / audio_id）。
  static String _rawOf(CloudSong song, List<String> keys) {
    for (final k in keys) {
      for (final e in song.raw.entries) {
        if (e.key.toLowerCase() != k) continue;
        final v = e.value;
        if (v is String && v.trim().isNotEmpty) return v.trim();
        if (v is num && v != 0) return '$v';
      }
    }
    return '';
  }

  MusicTrack _trackOf(CloudSong song, {String? directUrl}) {
    return MusicTrack(
      id: song.id,
      source: 'cloudmusic',
      title: song.title,
      artist: song.artist,
      album: song.album.isEmpty ? '云盘歌单' : song.album,
      cover: song.cover,
      duration: song.duration,
      extra: <String, dynamic>{
        'cloudProvider': _provider.key,
        'cloudId': song.id,
        'cloudAlbumId': song.albumId,
        'cloudAlbumAudioId': _rawOf(song, const <String>[
          'album_audio_id',
          'albumaudioid',
          'mixsongid',
        ]),
        'cloudAudioId': _rawOf(song, const <String>['audio_id', 'audioid']),
        'cloudSize': song.sizeBytes,
        'quality': song.sizeBytes > 20 * 1024 * 1024 ? 'flac' : '320k',
        if (directUrl != null) 'directUrl': directUrl,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final playing = context.watch<PlayerService>();
    final current = playing.current;
    final bg = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF0D1117)
        : const Color(0xFFF7F8FA);

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: <Widget>[
              SliverToBoxAdapter(child: _header(colors)),
              SliverToBoxAdapter(child: _tabs(colors)),
              if (_needLogin)
                SliverToBoxAdapter(child: _loginCard(colors))
              else if (_loading && _library == null)
                SliverToBoxAdapter(child: _loadingView(colors))
              else if (_error != null && _library == null)
                SliverToBoxAdapter(child: _errorCard(colors))
              else if (_library != null) ...<Widget>[
                SliverToBoxAdapter(child: _statsCard(colors)),
                SliverToBoxAdapter(child: _sortBar(colors)),
                if (_error != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                SliverList.builder(
                  itemCount: _songs.length,
                  itemBuilder: (BuildContext context, int index) {
                    final song = _songs[index];
                    return _songTile(
                      colors,
                      song,
                      index,
                      active: current?.uid == 'cloudmusic:${song.id}',
                      isPlaying: current?.uid == 'cloudmusic:${song.id}' &&
                          playing.isPlaying,
                    );
                  },
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 28)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 16, 6),
      child: Row(
        children: <Widget>[
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.surfaceContainer,
              ),
              child: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 17,
                color: colors.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'CLOUD LIBRARY',
                  style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.8,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '云盘歌单',
                  style: TextStyle(
                    fontSize: 24,
                    height: 1.1,
                    fontWeight: FontWeight.w900,
                    color: colors.onSurface,
                  ),
                ),
              ],
            ),
          ),
          if (!_needLogin)
            GestureDetector(
              onTap: _loading ? null : _load,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.surfaceContainer,
                ),
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(11),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: colors.onSurface,
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tabs(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Row(
        children: CloudMusicProvider.values.map((CloudMusicProvider p) {
          final active = _provider == p;
          return Expanded(
            child: GestureDetector(
              onTap: () => _switch(p),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOut,
                height: 44,
                margin: EdgeInsets.only(
                  right: p == CloudMusicProvider.values.last ? 0 : 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  gradient: active
                      ? LinearGradient(
                          colors: <Color>[p.brand, p.brandDeep],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        )
                      : null,
                  color: active ? null : colors.surfaceContainer,
                  boxShadow: active
                      ? <BoxShadow>[
                          BoxShadow(
                            color: p.brand.withValues(alpha: 0.34),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      p.brandIcon,
                      size: 17,
                      color: active ? Colors.white : colors.onSurface,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      p.shortLabel,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: active ? Colors.white : colors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _loginCard(MiuixColors colors) {
    final brand = _provider.brand;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          color: colors.surfaceContainer,
          border: Border.all(color: brand.withValues(alpha: 0.18)),
        ),
        child: Column(
          children: <Widget>[
            Container(
              width: 66,
              height: 66,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: <Color>[brand, brand.withValues(alpha: 0.6)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: brand.withValues(alpha: 0.35),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: const Icon(
                Icons.cloud_download_rounded,
                color: Colors.white,
                size: 30,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '连接${_provider.label}云盘',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _provider.loginHint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: GestureDetector(
                onTap: _openLoginPage,
                child: Container(
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    gradient: LinearGradient(
                      colors: <Color>[brand, _provider.brandDeep],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                  ),
                  child: const Text(
                    '扫码 / 手机验证码登录',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: _login,
              child: Text(
                '已登录过？直接粘贴 Cookie',
                style: TextStyle(
                  fontSize: 11.5,
                  color: colors.onSurfaceVariantSummary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadingView(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 60, 16, 0),
      child: Column(
        children: <Widget>[
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              valueColor: AlwaysStoppedAnimation<Color>(_provider.brand),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '正在读取${_provider.label}云盘…',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '歌曲较多时首次读取会稍慢，请不要退出',
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          color: colors.surfaceContainer,
        ),
        child: Column(
          children: <Widget>[
            Icon(Icons.error_outline_rounded, color: colors.error, size: 30),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: _miniButton(
                    colors,
                    '重新登录',
                    onTap: _openLoginPage,
                    filled: true,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _miniButton(colors, '重试', onTap: _load),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsCard(MiuixColors colors) {
    final lib = _library!;
    final brand = _provider.brand;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: LinearGradient(
            colors: <Color>[brand, _provider.brandDeep],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: brand.withValues(alpha: 0.30),
              blurRadius: 26,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Stack(
          children: <Widget>[
            Positioned(
              right: -18,
              top: -28,
              child: Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text(
                      '${lib.songs.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 42,
                        height: 1,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(left: 6, bottom: 5),
                      child: Text(
                        '首歌曲',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                      child: Text(
                        _provider.shortLabel,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    const Text(
                      '云盘容量',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      lib.quotaKnown
                          ? lib.quotaText
                          : '${lib.quotaText} · 总量未公开',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: lib.quotaKnown ? lib.usedRatio : 0.06,
                    minHeight: 7,
                    backgroundColor: Colors.white.withValues(alpha: 0.18),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.schedule_rounded,
                      size: 12,
                      color: Colors.white.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '更新于 ${_timeText(lib.fetchedAt)}',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.75),
                        fontSize: 10.5,
                      ),
                    ),
                    if (_enriching) ...<Widget>[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 9,
                        height: 9,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.4,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            Colors.white70,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '补全信息中',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.75),
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                    const Spacer(),
                    GestureDetector(
                      onTap: _logout,
                      child: Text(
                        '退出登录',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.8),
                          fontSize: 10.5,
                          decoration: TextDecoration.underline,
                          decorationColor: Colors.white54,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sortBar(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: CloudSort.values.map((CloudSort s) {
                  final active = _sort == s;
                  return GestureDetector(
                    onTap: () => setState(() => _sort = s),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        color: active
                            ? _provider.brand.withValues(alpha: 0.14)
                            : colors.surfaceContainer,
                        border: Border.all(
                          color: active
                              ? _provider.brand.withValues(alpha: 0.5)
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        s.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              active ? FontWeight.w700 : FontWeight.w500,
                          color: active
                              ? _provider.brand
                              : colors.onSurfaceVariantSummary,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          GestureDetector(
            onTap: () => setState(() => _ascending = !_ascending),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.surfaceContainer,
              ),
              child: Icon(
                _ascending
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 16,
                color: colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _songTile(
    MiuixColors colors,
    CloudSong song,
    int index, {
    required bool active,
    required bool isPlaying,
  }) {
    final busy = _busyId == song.id;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _play(song),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: active
              ? _provider.brand.withValues(alpha: 0.10)
              : colors.surfaceContainer.withValues(alpha: 0.55),
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 22,
              child: busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : active
                      ? Icon(
                          isPlaying
                              ? Icons.graphic_eq_rounded
                              : Icons.pause_rounded,
                          size: 16,
                          color: _provider.brand,
                        )
                      : Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
            ),
            const SizedBox(width: 10),
            _cover(song),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: active ? _provider.brand : colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    song.artist.isEmpty ? '未知歌手' : song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                if (song.duration != null)
                  Text(
                    _durationText(song.duration!),
                    style: TextStyle(
                      fontSize: 11,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                const SizedBox(height: 3),
                Text(
                  formatBytes(song.sizeBytes),
                  style: TextStyle(
                    fontSize: 10,
                    color: colors.onSurfaceVariantSummary.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _cover(CloudSong song) {
    if (song.cover != null && song.cover!.isNotEmpty) {
      return TrackCover(url: song.cover, size: 46, radius: 12);
    }
    return Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        gradient: LinearGradient(
          colors: <Color>[
            _provider.brand.withValues(alpha: 0.85),
            _provider.brandDeep,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: const Icon(
        Icons.music_note_rounded,
        color: Colors.white,
        size: 20,
      ),
    );
  }

  Widget _miniButton(
    MiuixColors colors,
    String label, {
    VoidCallback? onTap,
    bool filled = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(21),
          color: filled ? _provider.brand : colors.surfaceContainer,
          border: filled
              ? null
              : Border.all(color: colors.onSurface.withValues(alpha: 0.14)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: filled ? Colors.white : colors.onSurface,
          ),
        ),
      ),
    );
  }

  static String _durationText(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  static String _timeText(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}

/// 粘贴 Cookie 的登录面板。
class _CloudLoginSheet extends StatefulWidget {
  const _CloudLoginSheet({required this.provider});

  final CloudMusicProvider provider;

  @override
  State<_CloudLoginSheet> createState() => _CloudLoginSheetState();
}

class _CloudLoginSheetState extends State<_CloudLoginSheet> {
  final TextEditingController _controller = TextEditingController();
  bool _saving = false;
  String? _hint;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _hint = '先把 Cookie 粘贴进来');
      return;
    }
    if (!CloudMusicService.instance.looksValid(widget.provider, raw)) {
      setState(() => _hint = widget.provider == CloudMusicProvider.netease
          ? '这段内容里没找到 MUSIC_U，确认复制的是 music.163.com 的 Cookie'
          : '这段内容里缺少 userid 或 token，确认复制的是 kugou.com 的 Cookie');
      return;
    }
    setState(() {
      _saving = true;
      _hint = null;
    });
    await CloudMusicService.instance.setCookie(widget.provider, raw);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = widget.provider.brand;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF161C24)
              : Colors.white,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  color: colors.onSurface.withValues(alpha: 0.15),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: <Widget>[
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: brand.withValues(alpha: 0.14),
                  ),
                  child: Icon(widget.provider.brandIcon, size: 18, color: brand),
                ),
                const SizedBox(width: 10),
                Text(
                  '${widget.provider.label}云盘',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: colors.onSurface,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '1. 在浏览器打开 ${widget.provider == CloudMusicProvider.netease ? 'music.163.com' : 'www.kugou.com'} 并登录\n'
              '2. 电脑端按 F12 → Network，随便点一个请求，复制 Request Headers 里的 Cookie\n'
              '3. 把整段内容粘贴到下面',
              style: TextStyle(
                fontSize: 12,
                height: 1.7,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
            const SizedBox(height: 14),
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: colors.surfaceContainer,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: TextField(
                controller: _controller,
                minLines: 3,
                maxLines: 6,
                style: TextStyle(fontSize: 12.5, color: colors.onSurface),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: 'MUSIC_U=...; __csrf=...',
                  hintStyle: TextStyle(
                    fontSize: 12.5,
                    color: colors.onSurfaceVariantSummary.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
            if (_hint != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                _hint!,
                style: TextStyle(fontSize: 11.5, color: colors.error),
              ),
            ],
            const SizedBox(height: 18),
            GestureDetector(
              onTap: _saving ? null : _save,
              child: Container(
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: LinearGradient(
                    colors: <Color>[brand, widget.provider.brandDeep],
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                  ),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        '保存并进入云盘',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
