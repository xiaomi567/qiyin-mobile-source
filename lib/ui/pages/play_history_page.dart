import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../core/guazi_tone.dart';
import '../../models/music_track.dart';
import '../../services/play_history.dart';
import '../../services/player_service.dart';
import '../widgets/add_to_sheet.dart';
import '../widgets/track_cover.dart';
import 'player_page.dart';

/// 播放历史：重温最近听过的歌。
///
/// 三个刻意的取舍：
/// 1. **按歌去重** —— 一首歌听 20 次只占一行，「一共听过」也只算 1 首，
///    不然列表会被同一首歌刷满，统计也会虚高；
/// 2. 每条都存整首快照（含 extra），点一下就能重新取流，不依赖搜索兜底；
/// 3. 随机 / 顺序合并成一枚按钮：点一下就地切换，两个独立按钮在窄屏上
///    会把「播放全部」挤成很小一颗。
class PlayHistoryPage extends StatefulWidget {
  const PlayHistoryPage({super.key});

  @override
  State<PlayHistoryPage> createState() => _PlayHistoryPageState();
}

class _PlayHistoryPageState extends State<PlayHistoryPage> {
  /// 顺序 = 从最近听的那首往下放；随机 = 队列打散，首次也从随机那首起。
  bool _shuffle = false;
  bool _inited = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inited) return;
    _inited = true;
    // 跟着播放器当前的模式走，避免「这里显示顺序、放出来却是随机」
    _shuffle = context.read<PlayerService>().shuffle;
  }

  List<HistorySong> get _songs => PlayHistory.instance.songs;

  Future<void> _playAll() async {
    final list = _songs;
    if (list.isEmpty) return;
    final start = _shuffle ? Random().nextInt(list.length) : 0;
    await _play(list, start);
  }

  Future<void> _play(List<HistorySong> list, int index) async {
    if (list.isEmpty) return;
    final player = context.read<PlayerService>();
    if (player.shuffle != _shuffle) player.toggleShuffle();
    final tracks = list.map((e) => e.track).toList();
    final safe = index.clamp(0, tracks.length - 1);
    unawaited(player.playTrack(tracks[safe], queue: tracks));
    if (!mounted) return;
    unawaited(Navigator.of(context).push(playerRoute<void>()));
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final colors = MiuixTheme.of(ctx).colors;
        return AlertDialog(
          backgroundColor: Theme.of(ctx).brightness == Brightness.dark
              ? GuaziTone.darkCard
              : GuaziTone.lightCard,
          title: Text('清空播放历史？',
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
              )),
          content: Text(
            '只会删掉这台手机上的听歌记录，收藏和歌单不受影响。',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('取消',
                  style: TextStyle(color: colors.onSurfaceVariantSummary)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text('清空', style: TextStyle(color: colors.error)),
            ),
          ],
        );
      },
    );
    if (ok == true) {
      HapticFeedback.mediumImpact();
      await PlayHistory.instance.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
      appBar: AppBar(
        backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded,
              color: MiuixTheme.of(context).colors.onSurface),
        ),
        title: Text(
          '播放历史',
          style: TextStyle(
            color: MiuixTheme.of(context).colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        actions: [
          AnimatedBuilder(
            animation: PlayHistory.instance,
            builder: (context, _) {
              if (PlayHistory.instance.isEmpty) return const SizedBox.shrink();
              return IconButton(
                onPressed: _clear,
                tooltip: '清空',
                icon: Icon(Icons.delete_sweep_rounded,
                    size: 21,
                    color: MiuixTheme.of(context).colors.onSurfaceVariantSummary),
              );
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: AnimatedBuilder(
        animation: PlayHistory.instance,
        builder: (context, _) {
          final hist = PlayHistory.instance;
          if (hist.isEmpty) return _EmptyState(dark: dark);
          return ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              16,
              6,
              16,
              MediaQuery.paddingOf(context).bottom + 28,
            ),
            children: [
              _HeroCard(
                songs: hist.totalSongs,
                plays: hist.totalPlays,
                today: hist.todaySongs,
                dark: dark,
              ),
              const SizedBox(height: 20),
              _SectionTitle(
                title: '重温最近听过的歌曲',
                subtitle: 'REPLAY · 共 ${hist.totalSongs} 首',
                dark: dark,
              ),
              const SizedBox(height: 10),
              _ControlRow(
                shuffle: _shuffle,
                count: hist.totalSongs,
                dark: dark,
                onToggleMode: () {
                  HapticFeedback.selectionClick();
                  setState(() => _shuffle = !_shuffle);
                },
                onPlayAll: _playAll,
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < _songs.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HistoryTile(
                    entry: _songs[i],
                    dark: dark,
                    onTap: () => _play(_songs, i),
                    onLongPress: () => showAddToSheet(
                      context,
                      tracks: <MusicTrack>[_songs[i].track],
                    ),
                    onRemove: () =>
                        unawaited(PlayHistory.instance.remove(_songs[i].key)),
                  ),
                ),
              if (hist.totalPlays > hist.totalSongs) ...[
                const SizedBox(height: 14),
                _TopCard(songs: hist.top(5), dark: dark),
              ],
              const SizedBox(height: 18),
              _FooterNote(dark: dark),
            ],
          );
        },
      ),
    );
  }
}

/// 顶部大卡：一共听过多少首 + 三个小指标。
class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.songs,
    required this.plays,
    required this.today,
    required this.dark,
  });

  final int songs;
  final int plays;
  final int today;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final repeat = songs == 0 ? 1.0 : plays / songs;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF2B2340), Color(0xFF1B1B24), Color(0xFF221A2C)]
              : const [Color(0xFF5B4BD6), Color(0xFF7B5BF0), Color(0xFF4C6EF5)],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF5B4BD6).withValues(alpha: dark ? 0.18 : 0.26),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        children: [
          // 两个大圆做底纹，让整卡不那么平
          Positioned(
            right: -34,
            top: -46,
            child: _Bubble(
              size: 128,
              alpha: dark ? 0.10 : 0.13,
            ),
          ),
          Positioned(
            right: 46,
            bottom: -54,
            child: _Bubble(
              size: 84,
              alpha: dark ? 0.07 : 0.10,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.history_rounded,
                            size: 13, color: Colors.white),
                        const SizedBox(width: 4),
                        Text(
                          '一共听过',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.92),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '$songs',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 46,
                      height: 1,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1.2,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Text(
                      '首歌',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.82),
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (repeat >= 1.5)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      child: Text(
                        '平均每首 ${repeat.toStringAsFixed(1)} 次',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.9),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '按歌去重统计，同一首听多少次都只算一首',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.62),
                  fontSize: 11,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: Colors.white.withValues(alpha: dark ? 0.06 : 0.13),
                ),
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Row(
                  children: [
                    _MiniStat(value: '$plays', label: '累计播放'),
                    _Divider(),
                    _MiniStat(value: '$today', label: '今天听过'),
                    _Divider(),
                    _MiniStat(
                      value: _topArtist(),
                      label: '最常听的人',
                      small: true,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _topArtist() {
    final top = PlayHistory.instance.top(1);
    if (top.isEmpty) return '—';
    final a = top.first.track.artist.trim();
    if (a.isEmpty) return '未知歌手';
    return a.split(RegExp(r'[/、,&]')).first.trim();
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.size, required this.alpha});

  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: alpha),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.value,
    required this.label,
    this.small = false,
  });

  final String value;
  final String label;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white,
              fontSize: small ? 14 : 17,
              height: 1.15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.62),
              fontSize: 10.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 0.8,
      height: 20,
      color: Colors.white.withValues(alpha: 0.16),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({
    required this.title,
    required this.subtitle,
    required this.dark,
  });

  final String title;
  final String subtitle;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Container(
          width: 3.5,
          height: 15,
          margin: const EdgeInsets.only(right: 8, bottom: 1.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(2),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF7B5BF0), Color(0xFF4C6EF5)],
            ),
          ),
        ),
        Text(
          title,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        const Spacer(),
        Text(
          subtitle,
          style: TextStyle(
            color: colors.onSurfaceVariantSummary.withValues(alpha: 0.8),
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
          ),
        ),
      ],
    );
  }
}

/// 播放全部 + 合并成一枚的「随机 / 顺序」按钮。
class _ControlRow extends StatelessWidget {
  const _ControlRow({
    required this.shuffle,
    required this.count,
    required this.dark,
    required this.onToggleMode,
    required this.onPlayAll,
  });

  final bool shuffle;
  final int count;
  final bool dark;
  final VoidCallback onToggleMode;
  final VoidCallback onPlayAll;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Row(
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggleMode,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              color: shuffle
                  ? const Color(0xFF7B5BF0).withValues(alpha: dark ? 0.22 : 0.13)
                  : colors.surfaceContainerHighest.withValues(alpha: 0.55),
              border: Border.all(
                color: shuffle
                    ? const Color(0xFF7B5BF0).withValues(alpha: 0.42)
                    : colors.onSurfaceVariantSummary.withValues(alpha: 0.14),
              ),
            ),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (child, anim) => RotationTransition(
                    turns: Tween<double>(begin: 0.6, end: 1).animate(anim),
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: Icon(
                    shuffle
                        ? Icons.shuffle_rounded
                        : Icons.playlist_play_rounded,
                    key: ValueKey<bool>(shuffle),
                    size: 18,
                    color: shuffle
                        ? const Color(0xFF7B5BF0)
                        : colors.onSurfaceVariantSummary,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  shuffle ? '随机播放' : '顺序播放',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: shuffle
                        ? const Color(0xFF7B5BF0)
                        : colors.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPlayAll,
            child: Container(
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [Color(0xFF6D5BF0), Color(0xFF3B7BFF)],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF5B4BD6)
                        .withValues(alpha: dark ? 0.26 : 0.3),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.play_arrow_rounded,
                      size: 21, color: Colors.white),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      '播放全部 · $count 首',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 历史里的一行：封面 + 歌名 + 次数/时间 + 一句小寄语。
class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.dark,
    required this.onTap,
    required this.onLongPress,
    required this.onRemove,
  });

  final HistorySong entry;
  final bool dark;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final track = entry.track;
    return Dismissible(
      key: ValueKey<String>('hist-${entry.uid}'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) {
        HapticFeedback.lightImpact();
        onRemove();
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: colors.error.withValues(alpha: 0.14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_outline_rounded, size: 18, color: colors.error),
            const SizedBox(width: 5),
            Text('移除',
                style: TextStyle(
                  color: colors.error,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                )),
          ],
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 10, 12, 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
              border: Border.all(
                color: colors.onSurfaceVariantSummary.withValues(alpha: 0.07),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    TrackCover(url: track.cover, size: 54, radius: 14),
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: Colors.black.withValues(alpha: 0.16),
                        ),
                        alignment: Alignment.center,
                        child: Icon(Icons.play_arrow_rounded,
                            size: 22,
                            color: Colors.white.withValues(alpha: 0.92)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                              ),
                            ),
                          ),
                          if (entry.plays > 1) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                color: const Color(0xFF7B5BF0)
                                    .withValues(alpha: dark ? 0.2 : 0.1),
                              ),
                              child: Text(
                                '${entry.plays} 次',
                                style: const TextStyle(
                                  color: Color(0xFF7B5BF0),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${track.artist.isEmpty ? '未知歌手' : track.artist}'
                        ' · ${_ago(entry.lastPlayed)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.format_quote_rounded,
                              size: 12,
                              color: const Color(0xFFFF7A59)
                                  .withValues(alpha: 0.75)),
                          const SizedBox(width: 2),
                          Expanded(
                            child: Text(
                              _whisper(entry),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary
                                    .withValues(alpha: 0.92),
                                fontSize: 10.5,
                                height: 1.4,
                                fontStyle: FontStyle.italic,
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
        ),
      ),
    );
  }
}

/// 常听榜：次数相对第一名的横条，一眼看出偏爱的程度。
class _TopCard extends StatelessWidget {
  const _TopCard({required this.songs, required this.dark});

  final List<HistorySong> songs;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) return const SizedBox.shrink();
    final colors = MiuixTheme.of(context).colors;
    final maxPlays = songs.first.plays;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        border: Border.all(
          color: colors.onSurfaceVariantSummary.withValues(alpha: 0.07),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_fire_department_rounded,
                  size: 16, color: Color(0xFFFF7A59)),
              const SizedBox(width: 5),
              Text(
                '最常听',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                '重复的只算一首',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary
                      .withValues(alpha: 0.75),
                  fontSize: 10,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < songs.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Row(
                children: [
                  SizedBox(
                    width: 17,
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(
                        color: i == 0
                            ? const Color(0xFFFF7A59)
                            : colors.onSurfaceVariantSummary
                                .withValues(alpha: 0.7),
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  TrackCover(url: songs[i].track.cover, size: 34, radius: 9),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          songs[i].track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: maxPlays == 0
                                ? 0
                                : songs[i].plays / maxPlays,
                            minHeight: 3,
                            backgroundColor:
                                colors.surfaceContainerHighest
                                    .withValues(alpha: 0.5),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              const Color(0xFF7B5BF0)
                                  .withValues(alpha: 0.55 - i * 0.07),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${songs[i].plays} 次',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _FooterNote extends StatelessWidget {
  const _FooterNote({required this.dark});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Center(
      child: Column(
        children: [
          Icon(Icons.nightlight_round,
              size: 15,
              color: colors.onSurfaceVariantSummary.withValues(alpha: 0.5)),
          const SizedBox(height: 6),
          Text(
            '左滑可以从历史里移除一首歌',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary.withValues(alpha: 0.6),
              fontSize: 10.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.dark});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 60, left: 34, right: 34),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    const Color(0xFF7B5BF0).withValues(alpha: dark ? 0.2 : 0.12),
                    const Color(0xFF3B7BFF).withValues(alpha: dark ? 0.12 : 0.07),
                  ],
                ),
              ),
              child: const Icon(Icons.history_toggle_off_rounded,
                  size: 38, color: Color(0xFF7B5BF0)),
            ),
            const SizedBox(height: 18),
            Text(
              '还没有听歌记录',
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '随便放一首吧，听完它就会出现在这里，\n下次想再听，点一下就能回到那一秒。',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 12,
                height: 1.7,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 文案 ────────────────────────────────────────────────────────────────

/// 相对时间：刚刚 / 12 分钟前 / 今天 21:40 / 昨天 / 3 天前 / 5月12日。
String _ago(DateTime t) {
  final now = DateTime.now();
  final diff = now.difference(t);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  final today0 = DateTime(now.year, now.month, now.day);
  final day0 = DateTime(t.year, t.month, t.day);
  final days = today0.difference(day0).inDays;
  final hm = '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
  if (days == 0) return '今天 $hm';
  if (days == 1) return '昨天 $hm';
  if (days < 7) return '$days 天前';
  if (t.year == now.year) return '${t.month} 月 ${t.day} 日';
  return '${t.year} 年 ${t.month} 月 ${t.day} 日';
}

/// 听歌小寄语：按「听了几次 + 听的时段 + 隔了多久」挑一句，
/// 同一首歌用 uid 稳定选句，不会每次进页面都换一句（那样像随机噪声）。
String _whisper(HistorySong entry) {
  final plays = entry.plays;
  final t = entry.lastPlayed;
  final hour = t.hour;
  final days = DateTime.now().difference(t).inDays;
  final pool = <String>[];

  if (plays >= 50) {
    pool.add('已经听满 $plays 次了，这首歌算是住进来了。');
    pool.add('$plays 次。它大概知道你所有不想说话的时刻。');
  } else if (plays >= 20) {
    pool.add('循环了 $plays 次，旋律早就成了条件反射。');
    pool.add('$plays 次，副歌一响就知道下一句是什么。');
  } else if (plays >= 5) {
    pool.add('听过 $plays 次，属于「想听点什么」时的默认答案。');
    pool.add('$plays 次了，每次点开都像推开同一扇门。');
  } else if (plays == 1) {
    pool.add('只听过一次，也许值得再给它三分钟。');
  } else {
    pool.add('听过 $plays 次，还没听腻，说明它确实对味。');
  }

  if (hour >= 0 && hour < 5) {
    pool.add('那天凌晨 ${_hm(t)} 还在放它，夜一定很长。');
  } else if (hour >= 5 && hour < 9) {
    pool.add('清晨 ${_hm(t)} 的第一首歌，像给一天开了个头。');
  } else if (hour >= 12 && hour < 14) {
    pool.add('午休时间 ${_hm(t)}，这首歌陪你歇了一会儿。');
  } else if (hour >= 22) {
    pool.add('深夜 ${_hm(t)}，耳机音量大概调得很小。');
  }

  if (days >= 30) {
    pool.add('上一次听是一个多月前了，欢迎回来。');
  } else if (days >= 7) {
    pool.add('隔了 $days 天才又点开，旋律一点没生疏。');
  } else if (days == 0) {
    pool.add('今天刚听过，看来还挂在心上。');
  }

  final seed = entry.uid.codeUnits.fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff);
  return pool[seed % pool.length];
}

String _hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
