import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/cover_palette.dart';
import '../../core/theme_palette.dart';
import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/lyric_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../pages/lyrics_page.dart';
import '../pages/player_page.dart';
import '../pages/queue_page.dart';
import '../widgets/track_cover.dart';

/// 平板左栏：整块「正在播放」控制台。
///
/// 手机版把播放信息压进一条 84dp 的底栏，平板横屏直接拉伸会很空。
/// 这里改为占满高度的竖版控制台：大封面 + 歌词 + 进度 + 走带 + 音量，
/// 右侧完全留给内容浏览，两者不再抢同一块纵向空间。
class PadConsole extends StatefulWidget {
  const PadConsole({super.key, required this.width, this.onBrowse});

  final double width;

  /// 空态时「去挑一首」：由外壳切到「发现」页，控制台自己不关心页签逻辑。
  final VoidCallback? onBrowse;

  @override
  State<PadConsole> createState() => _PadConsoleState();
}

class _PadConsoleState extends State<PadConsole> {
  Lyrics? _lyrics;
  String? _lyricKey;
  Color? _tint;
  String? _tintKey;

  /// 封面 / 歌词 两种观感，默认封面（大图更镇得住左栏）。
  bool _showLyrics = false;

  String _keyOf(MusicTrack t) =>
      '${t.uid}|${t.extra['matchSource'] ?? ''}|${t.extra['matchId'] ?? ''}';

  /// 曲目变化后拉歌词 + 取封面主色，两者都只做一次。
  void _syncSide(MusicTrack track) {
    final key = _keyOf(track);
    if (key != _lyricKey) {
      _lyricKey = key;
      _lyrics = null;
      _loadLyrics(track, key);
    }
    if (key != _tintKey) {
      _tintKey = key;
      _loadTint(track);
    }
  }

  Future<void> _loadLyrics(MusicTrack track, String key) async {
    if (!mounted) return;
    final manager = context.read<PluginManager>();
    final service = context.read<LyricService>();
    final preferTtml = context.read<SettingsStore>().preferTtml;
    Lyrics? result;
    try {
      result = await service.fetchOnline(
        track,
        preferTtml: preferTtml,
        pluginLyric: () => manager.lyric(track),
      );
    } catch (_) {}
    if (!mounted || _lyricKey != key) return;
    setState(() => _lyrics = result);
  }

  Future<void> _loadTint(MusicTrack track) async {
    final key = _keyOf(track);
    final color = await CoverPalette.of(
      track.cover,
      fallback: Theme.of(context).colorScheme.primary,
    );
    if (!mounted || _tintKey != key) return;
    setState(() => _tint = color);
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;

    if (track != null) _syncSide(track);

    final tint = _tint ?? scheme.primary;
    final palette = context.watch<ThemePalette>();
    final dark = Theme.of(context).brightness == Brightness.dark;

    // 左栏底色与侧栏用同一套：直接取全局取色的页面色（和整机页面同色），
    // 顶部用种子色压深一点，两块拼起来是一整片连续的颜色。
    final base = dark ? palette.darkSurface : palette.lightSurface;
    final top = Color.lerp(base, palette.seed, 0.18)!;

    return Container(
      width: widget.width,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, base],
          stops: const [0.0, 0.62],
        ),
      ),
      child: Stack(
        children: [
          if (track != null && (track.cover ?? '').isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: 0.16,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 64, sigmaY: 64),
                    child: Image.network(
                      track.cover ?? '',
                      fit: BoxFit.cover,
                      cacheWidth: 180,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          Positioned.fill(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(scheme, track),
                Expanded(
                  child: track == null
                      ? _empty(scheme)
                      : _body(context, player, track, scheme, tint),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 顶部

  Widget _header(ColorScheme scheme, MusicTrack? track) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 16, 6),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  scheme.primary,
                  scheme.primary.withValues(alpha: 0.65),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Icon(
              Icons.graphic_eq_rounded,
              size: 18,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '栖音音乐',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: scheme.onSurface,
            ),
          ),
          const Spacer(),
          if (track != null)
            _GhostButton(
              icon: _showLyrics ? Icons.album_rounded : Icons.lyrics_outlined,
              tooltip: _showLyrics ? '看封面' : '看歌词',
              onTap: () => setState(() => _showLyrics = !_showLyrics),
            ),
          _GhostButton(
            icon: Icons.queue_music_rounded,
            tooltip: '播放队列',
            onTap: () => Navigator.of(
              context,
            ).push(queueRoute<void>()),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 空态

  Widget _empty(ColorScheme scheme) {
    // 空态不浪费这块大屏：把最近播放列出来，等于给左栏一个「随手播」的入口。
    final recent = context.watch<LibraryStore>().recent.take(5).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 26),
          Center(
            child: Container(
              width: 118,
              height: 118,
              decoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(30),
              ),
              child: Icon(
                Icons.album_outlined,
                size: 54,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Center(
            child: Text(
              '还没有播放歌曲',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '右侧挑一首，播放信息会出现在这里',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          if (widget.onBrowse != null) ...[
            const SizedBox(height: 18),
            Center(
              child: FilledButton.tonalIcon(
                onPressed: widget.onBrowse,
                icon: const Icon(Icons.explore_rounded, size: 17),
                label: const Text('去挑一首'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 11,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          if (recent.isNotEmpty) ...[
            const SizedBox(height: 34),
            Row(
              children: [
                Icon(
                  Icons.history_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
                const SizedBox(width: 7),
                Text(
                  '最近播放',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final t in recent)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () =>
                      context.read<PlayerService>().playTrack(t, queue: recent),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        TrackCover(url: t.cover, size: 38, radius: 9),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                t.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.62,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 主体

  Widget _body(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    ColorScheme scheme,
    Color tint,
  ) {
    // 封面尺寸跟着面板宽度走，避免窄分屏时撑破
    final artSize = (widget.width * 0.62).clamp(180.0, 300.0);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: _showLyrics
                ? _lyricStage(track, scheme, tint, artSize)
                : _artwork(track, scheme, tint, artSize),
          ),
          const SizedBox(height: 22),
          _titles(track, scheme),
          const SizedBox(height: 6),
          _metaRow(track, player, scheme),
          const SizedBox(height: 14),
          _progress(player, scheme, tint),
          const SizedBox(height: 6),
          _transport(player, scheme, tint),
          const SizedBox(height: 14),
          _volume(player, scheme),
        ],
      ),
    );
  }

  /// 大封面：圆角 + 投影 + 一圈同色晕影，别让它像贴纸。
  Widget _artwork(
    MusicTrack track,
    ColorScheme scheme,
    Color tint,
    double size,
  ) {
    return GestureDetector(
      onTap: () => Navigator.of(context).push(playerRoute()),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          boxShadow: [
            BoxShadow(
              color: tint.withValues(alpha: 0.34),
              blurRadius: 42,
              spreadRadius: -6,
              offset: const Offset(0, 18),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(26),
          child: Stack(
            fit: StackFit.expand,
            children: [
              TrackCover(url: track.cover, size: size, radius: 26),
              // 底部压一层薄暗，避免浅色封面上的角标看不清
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: size * 0.28,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.28),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 14,
                bottom: 12,
                right: 14,
                child: Row(
                  children: [
                    Icon(
                      Icons.fullscreen_rounded,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.9),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '点开大播放页',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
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

  /// 歌词舞台：当前行放大高亮，上下各留一行做上下文。
  Widget _lyricStage(
    MusicTrack track,
    ColorScheme scheme,
    Color tint,
    double size,
  ) {
    final lyrics = _lyrics;
    final player = context.read<PlayerService>();
    final idx = lyrics == null ? -1 : lyrics.indexAt(player.position);
    final lines = lyrics?.lines ?? const <LyricLine>[];

    String at(int i) =>
        (i >= 0 && i < lines.length) ? lines[i].text.trim() : '';

    return GestureDetector(
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const LyricsPage())),
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(tint.withValues(alpha: 0.34), scheme.surface),
              Color.alphaBlend(tint.withValues(alpha: 0.14), scheme.surface),
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: tint.withValues(alpha: 0.30),
              blurRadius: 38,
              spreadRadius: -8,
              offset: const Offset(0, 16),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (lines.isEmpty)
              Text(
                '暂无歌词',
                style: TextStyle(
                  fontSize: 15,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              )
            else ...[
              _lyricLine(at(idx - 1), 12.5, 0.42, scheme, 2),
              const SizedBox(height: 12),
              _lyricLine(at(idx), 17, 1, scheme, 3),
              const SizedBox(height: 12),
              _lyricLine(at(idx + 1), 12.5, 0.34, scheme, 2),
            ],
          ],
        ),
      ),
    );
  }

  Widget _lyricLine(
    String text,
    double size,
    double opacity,
    ColorScheme scheme,
    int maxLines,
  ) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      child: Text(
        text.isEmpty ? '· · ·' : text,
        key: ValueKey<String>('$text$size'),
        textAlign: TextAlign.center,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: size,
          height: 1.45,
          fontWeight: opacity > 0.9 ? FontWeight.w700 : FontWeight.w500,
          color: scheme.onSurface.withValues(alpha: opacity),
        ),
      ),
    );
  }

  Widget _titles(MusicTrack track, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          track.title.isEmpty ? '未知曲目' : track.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 20,
            height: 1.25,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          [
            if (track.artist.trim().isNotEmpty) track.artist.trim(),
            if (track.album.trim().isNotEmpty) track.album.trim(),
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
          ),
        ),
      ],
    );
  }

  /// 音质 / 音源 两个小标签，信息密度高但不吵。
  Widget _metaRow(MusicTrack track, PlayerService player, ColorScheme scheme) {
    return Wrap(
      spacing: 7,
      runSpacing: 6,
      children: [
        _chip(
          scheme,
          icon: Icons.graphic_eq_rounded,
          label: player.effectiveQuality.isEmpty
              ? '未知音质'
              : player.effectiveQuality,
        ),
        _chip(
          scheme,
          icon: Icons.wifi_tethering_rounded,
          label: _sourceLabel(player.effectiveSource),
        ),
      ],
    );
  }

  String _sourceLabel(String source) {
    switch (source) {
      case 'local':
        return '本地';
      case 'cloud':
      case 'cloudmusic':
        return '云盘';
      case 'netease':
        return '网易云';
      case 'kugou':
        return '酷狗';
      case 'qq':
        return 'QQ 音乐';
      default:
        return source.isEmpty ? '在线' : source;
    }
  }

  Widget _chip(
    ColorScheme scheme, {
    required IconData icon,
    required String label,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: scheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 进度

  Widget _progress(PlayerService player, ColorScheme scheme, Color tint) {
    final total = player.duration.inMilliseconds;
    final pos = player.position.inMilliseconds.clamp(0, total).toDouble();
    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3.5,
            activeTrackColor: tint,
            inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.10),
            thumbColor: tint,
            overlayColor: tint.withValues(alpha: 0.12),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          ),
          child: Slider(
            value: total <= 0 ? 0 : pos.toDouble(),
            max: total <= 0 ? 1 : total.toDouble(),
            onChanged: total <= 0
                ? null
                : (v) => player.seek(Duration(milliseconds: v.round())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            children: [
              Text(
                _fmt(player.position),
                style: TextStyle(
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
              const Spacer(),
              Text(
                _fmt(player.duration),
                style: TextStyle(
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // ---------------------------------------------------------------- 走带

  Widget _transport(PlayerService player, ColorScheme scheme, Color tint) {
    final playing = player.isPlaying;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _iconToggle(
          scheme,
          icon: Icons.shuffle_rounded,
          active: player.shuffle,
          activeColor: tint,
          onTap: player.toggleShuffle,
        ),
        _skipButton(
          scheme,
          Icons.skip_previous_rounded,
          () => player.previous(),
        ),
        _playButton(player, tint, playing),
        _skipButton(scheme, Icons.skip_next_rounded, () => player.next()),
        _iconToggle(
          scheme,
          icon: player.repeat ? Icons.repeat_one_rounded : Icons.repeat_rounded,
          active: player.repeat,
          activeColor: tint,
          onTap: player.toggleRepeat,
        ),
      ],
    );
  }

  Widget _playButton(PlayerService player, Color tint, bool playing) {
    return GestureDetector(
      onTap: player.toggle,
      child: Container(
        width: 58,
        height: 58,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: [
              tint,
              Color.alphaBlend(Colors.black.withValues(alpha: 0.18), tint),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: tint.withValues(alpha: 0.38),
              blurRadius: 18,
              offset: const Offset(0, 7),
            ),
          ],
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          size: 30,
          color: Colors.white,
        ),
      ),
    );
  }

  Widget _skipButton(ColorScheme scheme, IconData icon, VoidCallback onTap) {
    return IconButton(
      onPressed: onTap,
      iconSize: 30,
      splashRadius: 26,
      color: scheme.onSurface.withValues(alpha: 0.82),
      icon: Icon(icon),
    );
  }

  Widget _iconToggle(
    ColorScheme scheme, {
    required IconData icon,
    required bool active,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    return IconButton(
      onPressed: onTap,
      iconSize: 20,
      splashRadius: 22,
      color: active
          ? activeColor
          : scheme.onSurfaceVariant.withValues(alpha: 0.6),
      icon: Icon(icon),
    );
  }

  // ---------------------------------------------------------------- 音量

  Widget _volume(PlayerService player, ColorScheme scheme) {
    return Row(
      children: [
        Icon(
          player.volume <= 0.01
              ? Icons.volume_off_rounded
              : Icons.volume_up_rounded,
          size: 17,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              activeTrackColor: scheme.onSurface.withValues(alpha: 0.55),
              inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.10),
              thumbColor: scheme.onSurface.withValues(alpha: 0.7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            ),
            child: Slider(
              value: player.volume.clamp(0.0, 1.0),
              onChanged: player.setVolume,
            ),
          ),
        ),
      ],
    );
  }
}

/// 左栏顶部的轻量图标按钮：无边框、按下才有底色。
class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.icon, required this.onTap, this.tooltip});

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final btn = IconButton(
      onPressed: onTap,
      iconSize: 19,
      splashRadius: 20,
      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
      icon: Icon(icon),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}
