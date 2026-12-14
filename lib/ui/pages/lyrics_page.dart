import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../widgets/auto_image.dart';
import '../../core/app_config.dart';
import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/lyric_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/track_cover.dart';
import '../../core/net_image.dart';

/// 歌词页：模糊封面背景 + 逐行高亮 + 自动滚动。
class LyricsPage extends StatefulWidget {
  const LyricsPage({super.key, this.lyricScale = 1.0, this.apple = false});

  /// 歌词字号缩放（来自设置的歌词大小档位）。
  final double lyricScale;

  /// Apple Music 版式：封面全屏压暗 + 左对齐大字号逐行歌词 + 底部传输控件。
  /// 车机 CarPlay 播放页点封面进来的就是这个版本。
  final bool apple;

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  /// 三行对照时每行更高，否则原文 + 音译 + 翻译会挤在一起。
  /// 逐行按「有没有音译 / 译文」算额外行数，没有对照的歌保持原来的紧凑排版。
  int _extraRows(Lyrics? lyrics) {
    if (lyrics == null) return 0;
    return (lyrics.hasRoman ? 1 : 0) + (lyrics.hasTranslation ? 1 : 0);
  }

  double get _lineExtent =>
      (66 + _extraRows(_lyrics) * 20) * widget.lyricScale;

  final ScrollController _scroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};
  Lyrics? _lyrics;
  String? _uid;
  bool _loading = true;
  int _active = -1;
  double _paddingTop = 200;

  Color _accent = const Color(0xFF51607A);
  String? _accentSource;

  /// 歌词是否自动跟随播放进度（固定到当前行）。关闭后歌词不再自动滚动，
  /// 用户可自由浏览任意位置。
  bool _follow = true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;

    if (track == null) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0B0D),
        body: Center(
          child: Text('暂无播放', style: TextStyle(color: Colors.white54)),
        ),
      );
    }

    if (_uid != track.uid) {
      _uid = track.uid;
      _lyrics = null;
      _loading = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load(track));
    }
    if (track.cover != _accentSource) {
      _accentSource = track.cover;
      _loadAccent(track.cover);
    }

    // 音译 / 翻译对照：歌词页固定把译文、音译轨折叠到原文行下做三行展示，
    // 避免同一句出现两遍、逐行高亮来回跳；折叠必须在算 activeIndex 之前做。
    final rawLyrics = _lyrics;
    final lyrics = rawLyrics == null
        ? null
        : Lyrics(rawLyrics.displayLines(withTranslation: true));
    final activeIndex = lyrics?.indexAt(player.position) ?? -1;
    if (activeIndex != _active) {
      _active = activeIndex;
      if (_follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(activeIndex));
      }
    }

    if (widget.apple) {
      return _appleShell(context, player, track, lyrics, activeIndex);
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0B0D),
        body: GestureDetector(
          onTap: () => Navigator.of(context).maybePop(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _background(track.cover),
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      _accent.withValues(alpha: 0.35),
                      _accent.withValues(alpha: 0.72),
                      const Color(0xFF0B0B0D),
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    const SizedBox(height: 6),
                    Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    _header(track),
                    Expanded(
                      child: _loading
                          ? const Center(
                              child: SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white70,
                                ),
                              ),
                            )
                          : lyrics == null || lyrics.isEmpty
                              ? _empty(track)
                              : _lyricList(lyrics),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Apple Music 歌词页：大字号左对齐、当前行高亮，底部只剩播放控制。
  Widget _appleShell(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    Lyrics? lyrics,
    int activeIndex,
  ) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width > size.height * 1.05;
    final extra = _extraRows(lyrics);
    final lineExtent =
        ((wide ? 74.0 : 62.0) + extra * 20) * widget.lyricScale;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0B0D),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _background(track.cover),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.black.withValues(alpha: 0.32),
                    _accent.withValues(alpha: 0.42),
                    Colors.black.withValues(alpha: 0.86),
                  ],
                  stops: const [0.0, 0.48, 1.0],
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 56 : 24,
                  wide ? 22 : 12,
                  wide ? 56 : 20,
                  wide ? 26 : 16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _CircleTap(
                          icon: Icons.keyboard_arrow_down_rounded,
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.92),
                                  fontSize: wide ? 18 : 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                track.artist.isEmpty ? '未知歌手' : track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  fontSize: wide ? 13 : 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _lyricLock(track),
                      ],
                    ),
                    Expanded(
                      child: _loading
                          ? const Center(
                              child: SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white70,
                                ),
                              ),
                            )
                          : lyrics == null || lyrics.isEmpty
                          ? _empty(track)
                          : _appleLyricList(lyrics, lineExtent),
                    ),
                    _appleControls(player, track, wide),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _appleLyricList(Lyrics lyrics, double lineExtent) {
    return ShaderMask(
      shaderCallback: (rect) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, 0.14, 0.88, 1.0],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: ListView.builder(
        controller: _scroll,
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.symmetric(vertical: 120 * widget.lyricScale),
        itemExtent: lineExtent,
        itemCount: lyrics.lines.length,
        itemBuilder: (context, index) {
          final active = index == _active;
          final distance = (index - _active).abs();
          final opacity = active
              ? 1.0
              : (0.50 - distance * 0.085).clamp(0.10, 0.50).toDouble();
          final lineKey = _lineKeys.putIfAbsent(index, GlobalKey.new);
          return Align(
            key: lineKey,
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: opacity),
                    fontSize: (active ? 34 : 32) * widget.lyricScale,
                    height: 1.16,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    letterSpacing: -0.4,
                  ),
                  child: Text(
                    lyrics.lines[index].text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // 三行对照：原文 → 音译（罗马音 / 谐音）→ 翻译。
                // 平台没给音译时这一行自动隐藏，翻译上移，不留空白。
                if ((lyrics.lines[index].roman ?? '').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      lyrics.lines[index].roman!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: (active ? 15.5 : 14.5) * widget.lyricScale,
                        height: 1.25,
                        fontWeight: FontWeight.w500,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                if ((lyrics.lines[index].translation ?? '').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      lyrics.lines[index].translation!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.62),
                        fontSize: (active ? 17 : 16) * widget.lyricScale,
                        height: 1.25,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _appleControls(PlayerService player, MusicTrack track, bool wide) {
    final total = track.duration?.inSeconds ?? 0;
    final pos = player.position.inSeconds.clamp(0, total > 0 ? total : 1 << 30);
    final ratio = total <= 0 ? 0.0 : (pos / total).clamp(0.0, 1.0);

    String fmt(int sec) {
      final m = (sec ~/ 60).toString().padLeft(1, '0');
      final s = (sec % 60).toString().padLeft(2, '0');
      return '$m:$s';
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 3,
            backgroundColor: Colors.white.withValues(alpha: 0.18),
            valueColor: AlwaysStoppedAnimation<Color>(
              Colors.white.withValues(alpha: 0.9),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              fmt(pos),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 11.5,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
            const Spacer(),
            Text(
              fmt(total),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 11.5,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        SizedBox(height: wide ? 14 : 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              iconSize: wide ? 40 : 34,
              onPressed: player.previous,
              icon: const Icon(Icons.skip_previous_rounded),
              color: Colors.white,
            ),
            SizedBox(width: wide ? 26 : 14),
            IconButton.filled(
              iconSize: wide ? 42 : 36,
              style: IconButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.16),
              ),
              onPressed: player.toggle,
              icon: Icon(
                player.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
              ),
              color: Colors.white,
            ),
            SizedBox(width: wide ? 26 : 14),
            IconButton(
              iconSize: wide ? 40 : 34,
              onPressed: player.next,
              icon: const Icon(Icons.skip_next_rounded),
              color: Colors.white,
            ),
          ],
        ),
      ],
    );
  }

  Widget _header(MusicTrack track) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 20, 10),
      child: Row(
        children: [
          Hero(
            tag: 'player-cover',
            createRectTween: (begin, end) =>
                MaterialRectArcTween(begin: begin, end: end),
            child: TrackCover(url: track.cover, size: 58, radius: 10),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  track.artist.isEmpty ? '未知歌手' : track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.6),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          _lyricLock(track),
        ],
      ),
    );
  }

  Widget _lyricLock(MusicTrack track) {
    return IconButton(
      onPressed: () => setState(() => _follow = !_follow),
      icon: Icon(
        _follow ? Icons.lock_rounded : Icons.lock_open_rounded,
        color: Colors.white.withValues(alpha: 0.85),
        size: 22,
      ),
      tooltip: _follow ? '歌词已固定（自动跟随）' : '歌词未固定（可自由浏览）',
    );
  }

  Widget _lyricList(Lyrics lyrics) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = math.max(120.0, constraints.maxHeight * 0.32);
        _paddingTop = padding;

        return ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, 0.16, 0.86, 1.0],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: ListView.builder(
            controller: _scroll,
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(top: padding, bottom: padding),
            itemExtent: _lineExtent,
            itemCount: lyrics.lines.length,
            itemBuilder: (context, index) {
              final active = index == _active;
              final distance = (index - _active).abs();
              final opacity = active
                  ? 1.0
                  : (0.78 - distance * 0.14).clamp(0.14, 0.78).toDouble();
              final baseStyle = DefaultTextStyle.of(context).style;
              final lineKey = _lineKeys.putIfAbsent(index, GlobalKey.new);

              return Padding(
                key: lineKey,
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeOutCubic,
                        style: baseStyle.copyWith(
                          color: Colors.white.withValues(alpha: opacity),
                          fontSize: (active ? 27 : 25) * widget.lyricScale,
                          fontWeight:
                              active ? FontWeight.w700 : FontWeight.w500,
                          height: 1.2,
                        ),
                        child: Text(
                          lyrics.lines[index].text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // 三行对照：原文 → 音译 → 翻译（缺失自动隐藏）
                      if ((lyrics.lines[index].roman ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            lyrics.lines[index].roman!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.78),
                              fontSize: (active ? 14 : 13) * widget.lyricScale,
                              height: 1.25,
                              fontWeight: FontWeight.w500,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      if ((lyrics.lines[index].translation ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            lyrics.lines[index].translation!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: (active ? 15 : 14) * widget.lyricScale,
                              height: 1.25,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _empty(MusicTrack track) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lyrics_outlined,
            size: 42,
            color: Colors.white.withValues(alpha: 0.25),
          ),
          const SizedBox(height: 12),
          Text(
            '暂无歌词',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.7),
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${AppConfig.sourceName(track.source)} · 纯音乐或未收录',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.4),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _background(String? cover) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 600),
      color: _accent,
      child: cover == null || cover.isEmpty
          ? const SizedBox.expand()
          : ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: AutoImage(
                imageUrl: cover,
                httpHeaders: imageHeaders(cover),
                fit: BoxFit.cover,
                // 高斯模糊背景：解码原图再模糊等于白烧内存/GPU。
                memCacheWidth: 300,
                errorWidget: (_, __, ___) => const SizedBox.expand(),
              ),
            ),
    );
  }

  Future<void> _load(MusicTrack track) async {
    setState(() => _loading = true);
    final player = context.read<PlayerService>();

    final manager = context.read<PluginManager>();
    final lyricService = context.read<LyricService>();
    final preferTtml = context.read<SettingsStore>().preferTtml;

    Lyrics? result;
    try {
      result = await lyricService.fetchOnline(
        track,
        preferTtml: preferTtml,
        pluginLyric: () => manager.lyric(track),
      );
    } catch (_) {
      result = null;
    }

    if (!mounted || _uid != track.uid) return;
    setState(() {
      _lyrics = result;
      _loading = false;
    });
    // 与 build 里的折叠保持一致，否则首次定位会滚到错的行。
    final folded = result == null
        ? null
        : Lyrics(result.displayLines(withTranslation: true));
    final index = folded?.indexAt(player.position) ?? -1;
    _active = index;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(index));
  }

  Future<void> _loadAccent(String? url) async {
    final color = await CoverPalette.of(url);
    if (!mounted || _accentSource != url) return;
    setState(() => _accent = color);
  }

  void _scrollTo(int index) {
    if (index < 0) return;

    // 优先用 ensureVisible：由 Scrollable 自己算偏移，歌词行天然对齐到 35% 高度。
    final lineContext = _lineKeys[index]?.currentContext;
    if (lineContext != null && lineContext.mounted) {
      Scrollable.ensureVisible(
        lineContext,
        alignment: 0.35,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
      return;
    }

    if (!_scroll.hasClients) return;
    final viewport = _scroll.position.viewportDimension;
    final target = (index * _lineExtent + _paddingTop - viewport * 0.32)
        .clamp(0.0, _scroll.position.maxScrollExtent)
        .toDouble();
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }
}

/// Apple Music 歌词页左上角的圆形返回键（半透明黑底 + 白图标）。
class _CircleTap extends StatelessWidget {
  const _CircleTap({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.12),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
