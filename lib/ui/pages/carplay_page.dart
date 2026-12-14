import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_config.dart';
import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../widgets/track_cover.dart';
import 'lyrics_page.dart';

/// 苹果 CarPlay 风格播放页（车机 Now Playing 模板，白底版）。
///
/// 左侧歌名 / 歌手 / 专辑 + 传输键，右侧大封面；Row 底对齐让封面底边与
/// 「下一首」按钮落在同一条基线。强调色仍跟随封面取色，只用在进度条、
/// 选中态药丸与封面投影上，整页底色保持白色。
class CarPlayPage extends StatefulWidget {
  const CarPlayPage({super.key, this.onPickSkin});

  /// 车机端从这里切皮肤（手机 / 平板传 null，不显示入口）。
  final VoidCallback? onPickSkin;

  @override
  State<CarPlayPage> createState() => _CarPlayPageState();
}

class _CarPlayPageState extends State<CarPlayPage> {
  Color _accent = const Color(0xFF4E7D63);
  String? _accentSource;

  static const Color _ink = Colors.white;
  static const Color _sub = Color(0xB8FFFFFF);
  static const Color _faint = Color(0x8AFFFFFF);
  static const Color _line = Color(0x3DFFFFFF);

  void _syncAccent(String? url) {
    if (url == _accentSource) return;
    _accentSource = url;
    if (url == null || url.isEmpty) {
      setState(() => _accent = const Color(0xFF4E7D63));
      return;
    }
    CoverPalette.of(url, fallback: _accent).then((c) {
      if (!mounted || _accentSource != url) return;
      setState(() => _accent = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final track = player.current;
    final size = MediaQuery.sizeOf(context);

    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncAccent(track?.cover),
    );

    // 整页跟随封面取色：左上偏亮 → 主色 → 右下压暗。
    final lit = Color.lerp(_accent, Colors.white, 0.20)!;
    final deep = Color.lerp(_accent, Colors.black, 0.55)!;

    final wide = size.width > size.height * 1.05;
    final titleSize = wide ? (size.height * 0.058).clamp(26.0, 46.0) : 28.0;
    final artistSize = wide ? (size.height * 0.028).clamp(15.0, 22.0) : 17.0;

    final title = track?.title ?? '未在播放';
    final artist =
        (track == null || track.artist.isEmpty) ? '选一首歌开始' : track.artist;
    final album = (track?.album ?? '').trim();

    final pos = player.position.inSeconds.toDouble();
    final total = (track?.duration?.inSeconds ?? 0).toDouble();

    final coverSize = wide
        ? (size.height * 0.50).clamp(180.0, 440.0)
        : (size.shortestSide * 0.62).clamp(180.0, 380.0);

    final cover = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.34),
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: GestureDetector(
        // 点封面进歌词页（Apple Music 版式），与 CarPlay 原生的
        // 「封面 → 歌词」手势一致。
        onTap: track == null
            ? null
            : () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const LyricsPage(apple: true),
                  ),
                ),
        child: TrackCover(
          url: track?.cover ?? '',
          size: coverSize,
          radius: 12,
        ),
      ),
    );

    final header = Row(
      children: [
        _CircleButton(
          icon: Icons.arrow_back_ios_new_rounded,
          onTap: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 14),
        // 点「CarPlay」直接切播放页皮肤（原来是右侧的调色板按钮，
        // 和音源角标挤在一起，看着像「网易云旁边的按钮」，去掉后更干净）。
        GestureDetector(
          onTap: widget.onPickSkin,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'CarPlay',
                  style: TextStyle(
                    color: _sub,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
                if (widget.onPickSkin != null) ...[
                  const SizedBox(width: 5),
                  Icon(
                    Icons.unfold_more_rounded,
                    size: 15,
                    color: _sub.withValues(alpha: 0.8),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Spacer(),
        if (track != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              _sourceName(track),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );

    final textBlock = Column(
      crossAxisAlignment:
          wide ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 2,
          textAlign: wide ? TextAlign.start : TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: _ink,
            fontSize: titleSize,
            height: 1.1,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: wide ? TextAlign.start : TextAlign.center,
          style: TextStyle(
            color: _sub,
            fontSize: artistSize,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (album.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            album,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: TextStyle(
              color: _faint,
              fontSize: wide ? artistSize - 3 : 14,
            ),
          ),
        ],
      ],
    );

    final transport = Row(
      mainAxisAlignment:
          wide ? MainAxisAlignment.start : MainAxisAlignment.center,
      children: [
        _TransportTap(
          icon: Icons.skip_previous_rounded,
          color: _ink,
          size: wide ? 54 : 44,
          onTap: player.previous,
        ),
        SizedBox(width: wide ? 34 : 24),
        _TransportTap(
          icon:
              player.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: _ink,
          size: wide ? 70 : 60,
          onTap: player.toggle,
        ),
        SizedBox(width: wide ? 34 : 24),
        _TransportTap(
          icon: Icons.skip_next_rounded,
          color: _ink,
          size: wide ? 54 : 44,
          onTap: player.next,
        ),
      ],
    );

    final progress = _ProgressBar(
      accent: _accent,
      trackColor: _line,
      textColor: _sub,
      position: Duration(seconds: pos.round()),
      total: Duration(seconds: total.round()),
      onSeek: (d) => player.seek(d),
      wide: wide,
    );

    final utilities = Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _UtilTap(
          icon: player.repeat ? Icons.repeat_one_rounded : Icons.repeat_rounded,
          active: player.repeat,
          accent: _accent,
          idleColor: _sub,
          onTap: player.toggleRepeat,
        ),
        _UtilTap(
          icon: Icons.shuffle_rounded,
          active: player.shuffle,
          accent: _accent,
          idleColor: _sub,
          onTap: player.toggleShuffle,
        ),
        if (track != null)
          _UtilTap(
            icon: library.isFavorite(track)
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            active: library.isFavorite(track),
            activeColor: const Color(0xFFFF5A6E),
            accent: _accent,
            idleColor: _sub,
            onTap: () => library.toggleFavorite(track),
          )
        else
          _UtilTap(
            icon: Icons.favorite_border_rounded,
            accent: _accent,
            idleColor: _sub,
            onTap: () {},
          ),
        _UtilTap(
          icon: Icons.queue_music_rounded,
          accent: _accent,
          idleColor: _sub,
          onTap: () => _showQueue(context),
        ),
        _UtilTap(
          icon: Icons.timer_outlined,
          accent: _accent,
          idleColor: _sub,
          onTap: () => _pickSleepTimer(context, player),
        ),
      ],
    );

    final body = wide
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // 左：歌名 + 传输键；右：大封面。底对齐 → 封面底边与
              // 「下一首」按钮同一条基线。
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        textBlock,
                        SizedBox(height: size.height * 0.055),
                        transport,
                      ],
                    ),
                  ),
                  const SizedBox(width: 26),
                  cover,
                ],
              ),
              Column(
                children: [
                  progress,
                  const SizedBox(height: 10),
                  utilities,
                ],
              ),
            ],
          )
        : SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 16),
                cover,
                const SizedBox(height: 26),
                textBlock,
                const SizedBox(height: 22),
                transport,
                const SizedBox(height: 18),
                progress,
                const SizedBox(height: 6),
                utilities,
              ],
            ),
          );

    // 车机 CarPlay：上滑上一首、下滑下一首（与手机版相反，跟随 CarPlay 手势）。
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -220) {
          player.previous();
        } else if (v > 220) {
          player.next();
        }
      },
      child: Scaffold(
      backgroundColor: deep,
      body: Stack(
        children: [
          // 白底 + 顶部一层极淡的封面色晕
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [lit, _accent, deep],
                  stops: const [0, 0.55, 1],
                ),
              ),
            ),
          ),
          if (track != null && (track.cover ?? '').isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: 0.18,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40),
                    child: Image.network(
                      track.cover ?? '',
                      fit: BoxFit.cover,
                      cacheWidth: 240,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                wide ? 40 : 22,
                wide ? 18 : 10,
                wide ? 40 : 22,
                wide ? 22 : 16,
              ),
              child: Column(
                children: [
                  header,
                  const SizedBox(height: 14),
                  Expanded(child: body),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  /// 爱心右侧按钮：列出当前播放队列，点任意一首直接跳播。
  /// 车机屏幕宽、按钮远，弹层用大字号 + 高行高，行车时也好点。
  void _showQueue(BuildContext context) {
    final player = context.read<PlayerService>();
    final library = context.read<LibraryStore>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF101319),
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 760),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.78,
          child: AnimatedBuilder(
            animation: player,
            builder: (context, _) {
              final queue = player.queue;
              final current = player.current;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 18, 14, 10),
                    child: Row(
                      children: [
                        const Text(
                          '播放列表',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          '共 ${queue.length} 首',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.45),
                            fontSize: 13,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          iconSize: 26,
                          color: Colors.white70,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                  Expanded(
                    child: queue.isEmpty
                        ? Center(
                            child: Text(
                              '播放列表是空的',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.5),
                                fontSize: 16,
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: queue.length,
                            itemBuilder: (_, i) {
                              final t = queue[i];
                              final playing = current != null &&
                                  current.uid == t.uid;
                              final liked = library.isFavorite(t);
                              return Material(
                                color: playing
                                    ? _accent.withValues(alpha: 0.20)
                                    : Colors.transparent,
                                child: InkWell(
                                  onTap: () {
                                    player.playQueueAt(i);
                                    Navigator.of(sheetContext).pop();
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 20,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 26,
                                          child: playing
                                              ? Icon(
                                                  Icons.graphic_eq_rounded,
                                                  size: 20,
                                                  color: _accent,
                                                )
                                              : Text(
                                                  '${i + 1}',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    color: Colors.white
                                                        .withValues(alpha: 0.38),
                                                  ),
                                                ),
                                        ),
                                        const SizedBox(width: 12),
                                        TrackCover(
                                          url: t.cover,
                                          size: 48,
                                          radius: 8,
                                        ),
                                        const SizedBox(width: 14),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                t.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: playing
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                  color: playing
                                                      ? _accent
                                                      : Colors.white,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                t.artist.isEmpty
                                                    ? '未知歌手'
                                                    : t.artist,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: Colors.white
                                                      .withValues(alpha: 0.48),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (liked)
                                          const Padding(
                                            padding: EdgeInsets.only(left: 8),
                                            child: Icon(
                                              Icons.favorite_rounded,
                                              size: 16,
                                              color: Color(0xFFFF5A6E),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _pickSleepTimer(
      BuildContext context, PlayerService player) async {
    final options = <String, Duration?>{
      '关闭定时': null,
      '15 分钟': const Duration(minutes: 15),
      '30 分钟': const Duration(minutes: 30),
      '60 分钟': const Duration(minutes: 60),
    };
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1C1F22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '睡眠定时',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final e in options.entries)
              ListTile(
                title: Text(
                  e.key,
                  style: const TextStyle(color: Color(0xB8FFFFFF)),
                ),
                onTap: () => Navigator.of(ctx).pop(e.key),
              ),
          ],
        ),
      ),
    );
    if (picked != null && options.containsKey(picked)) {
      player.setSleepTimer(options[picked]);
    }
  }

  String _sourceName(MusicTrack track) {
    var s = track.source;
    final i = s.indexOf(':');
    if (i > 0) s = s.substring(i + 1);
    if (s == 'local') return '本地音乐';
    if (s == 'sd' || s == 'qs' || s == 'sd2' || s == 'sd3') return '汽水音乐';
    final n = AppConfig.sourceName(s);
    return n.isEmpty ? '在线音源' : n;
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: 26,
      child: Container(
        width: 42,
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          Icons.arrow_back_ios_new_rounded,
          size: 18,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// 传输键：无底板大图标。
class _TransportTap extends StatelessWidget {
  const _TransportTap({
    required this.icon,
    required this.onTap,
    required this.color,
    this.size = 48,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: size * 0.8,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(icon, size: size, color: color),
      ),
    );
  }
}

/// 底部功能键：选中态用封面主色圆角药丸 + 白图标。
class _UtilTap extends StatelessWidget {
  const _UtilTap({
    required this.icon,
    required this.onTap,
    required this.accent,
    required this.idleColor,
    this.active = false,
    this.activeColor,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color accent;
  final Color idleColor;
  final bool active;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final on = active;
    final pill = on && activeColor == null;
    final fg = on
        ? (activeColor == null ? const Color(0xFF14181C) : activeColor!)
        : idleColor;
    return InkResponse(
      onTap: onTap,
      radius: 34,
      child: Container(
        width: 60,
        height: 44,
        alignment: Alignment.center,
        decoration: pill
            ? BoxDecoration(
                color: Colors.white.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(13),
              )
            : null,
        child: Icon(icon, size: 25, color: fg),
      ),
    );
  }
}

/// 进度条：细长圆角、无可见滑块；左当前时间，右剩余时间（负值）。
class _ProgressBar extends StatelessWidget {
  const _ProgressBar({
    required this.accent,
    required this.trackColor,
    required this.textColor,
    required this.position,
    required this.total,
    required this.onSeek,
    required this.wide,
  });

  final Color accent;
  final Color trackColor;
  final Color textColor;
  final Duration position;
  final Duration total;
  final ValueChanged<Duration> onSeek;
  final bool wide;

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final t = total.inMilliseconds;
    final p = t <= 0 ? 0.0 : (position.inMilliseconds / t).clamp(0.0, 1.0);
    final remain = total - position;

    return Column(
      children: [
        LayoutBuilder(
          builder: (context, c) {
            void seekAt(double dx) {
              if (t <= 0) return;
              final ratio = (dx / c.maxWidth).clamp(0.0, 1.0);
              onSeek(Duration(milliseconds: (t * ratio).round()));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => seekAt(d.localPosition.dx),
              onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
              child: SizedBox(
                height: 26,
                child: Align(
                  alignment: Alignment.center,
                  child: SizedBox(
                    height: 5,
                    width: double.infinity,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: Stack(
                        children: [
                          Positioned.fill(child: ColoredBox(color: trackColor)),
                          Positioned.fill(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: p,
                                heightFactor: 1,
                                child: ColoredBox(color: accent),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _fmt(position),
              style: TextStyle(
                color: textColor,
                fontSize: wide ? 15 : 13,
                fontWeight: FontWeight.w500,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
            Text(
              t <= 0
                  ? '--:--'
                  : '-${_fmt(remain.isNegative ? Duration.zero : remain)}',
              style: TextStyle(
                color: textColor,
                fontSize: wide ? 15 : 13,
                fontWeight: FontWeight.w500,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
