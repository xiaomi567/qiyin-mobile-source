import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'carplay_page.dart';
import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/lyric_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../theme/tv_theme.dart';
import '../widgets/car_actions.dart';
import '../widgets/track_cover.dart';

/// 车机播放页：左封面、右歌词，底部常驻控制条。
///
/// 开车时的第一诉求是「看得清、点得准」，所以：
/// 封面只占左侧 40%，歌词字号 26/18 两档，控制条按钮 72dp 起。
class CarPlayerPage extends StatefulWidget {
  const CarPlayerPage({super.key});

  @override
  State<CarPlayerPage> createState() => _CarPlayerPageState();
}

class _CarPlayerPageState extends State<CarPlayerPage> {
  Lyrics? _lyrics;
  String? _key;
  /// 封面主色：澄光皮肤的整屏配色由它推出，换歌即变。
  Color _accent = const Color(0xFF51607A);
  String? _accentSource;

  String _keyOf(MusicTrack t) =>
      '${t.uid}|${t.extra['matchSource'] ?? ''}|${t.extra['matchId'] ?? ''}';

  Future<void> _loadAccent(String? url) async {
    final color = await CoverPalette.of(url);
    if (!mounted || _accentSource != url) return;
    setState(() => _accent = color);
  }

  void _sync(MusicTrack track) {
    if (track.cover != _accentSource) {
      _accentSource = track.cover;
      _loadAccent(track.cover);
    }
    final key = _keyOf(track);
    if (key == _key) return;
    _key = key;
    _lyrics = null;
    _load(track, key);
  }

  Future<void> _load(MusicTrack track, String key) async {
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
    if (!mounted || _key != key) return;
    setState(() => _lyrics = result);
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    // 澄光皮肤：车机端跟随手机 / 平板的选择，换成暖橙到深蓝的柔光底。
    final clear = player.skin == 'clear';

    if (track != null) _sync(track);

    // CarPlay 版式（车机默认）：苹果 CarPlay Now Playing —— 左文字控制 + 右大封面。
    if (player.skin == 'carplay') {
      return CarPlayPage(onPickSkin: () => _skinSheet(context));
    }

    // 栖音Car专属：一版独立的沉浸式版式（左文字控制 / 右方封面），
    // 整屏配色由封面主色自动推出，与其它端皮肤互不影响。
    if (player.skin == 'car') {
      return Scaffold(
        backgroundColor: const Color(0xFF0A0A0C),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _qiyinAmbient(track),
            SafeArea(
              child: track == null
                  ? Center(
                      child: Text(
                        '还没有播放歌曲',
                        style: TextStyle(
                          fontSize: 20,
                          color: Colors.white.withValues(alpha: 0.6),
                        ),
                      ),
                    )
                  : _QiyinCarSkin(
                      track: track,
                      onPickSkin: () => _skinSheet(context),
                    ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: clear
          ? CoverPalette.clearRamp(_accent)[2]
          : TvPalette.bgBottom,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 沉浸背景：当前封面重度模糊 + 由深到更深的竖向渐变，
          // 车内光线下不刺眼，但整页有明确的「这张专辑」氛围。
          Positioned.fill(child: _ambient(track, clear: clear)),
          SafeArea(
            child: Column(
              children: [
                _topBar(context, track, scheme),
                Expanded(
                  child: track == null
                      ? Center(
                          child: Text(
                            '还没有播放歌曲',
                            style: TextStyle(
                              fontSize: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : _body(context, player, track, scheme),
                ),
                // 沉浸式控制条：不铺整块深色底栏，控件直接浮在取色背景上，
                // 封面与歌词因此能一直排到屏幕边缘，和 CarPlay 一个观感。
                if (track != null)
                  _ImmersiveBar(
                    accent: _accent,
                    onQueue: () => _queueSheet(context),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 播放列表：沉浸式播放页底部的「队列」按钮打开，点任意一首直接跳播。
  void _queueSheet(BuildContext context) {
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
                              final playing =
                                  current != null && current.uid == t.uid;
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
                                                  color: Colors.white,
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
                                                  color: Colors.white,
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

  /// 栖音Car 背景：封面重度模糊铺底 → 主色光晕 → 左上亮右下暗。
  /// 车内光线杂，压暗一档同时保留封面本身的暖调，观感和参考图一致。
  Widget _qiyinAmbient(MusicTrack? track) {
    final cover = track?.cover;
    final accent = _accent;
    final glow = Color.lerp(accent, Colors.white, 0.36)!;
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0xFF0A0A0C)),
        if (cover != null && cover.isNotEmpty)
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 64, sigmaY: 64),
            child: Image.network(
              cover,
              fit: BoxFit.cover,
              cacheWidth: 520,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        // 主色光晕：换歌即整屏换色调
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.45, -0.75),
              radius: 1.5,
              colors: [
                accent.withValues(alpha: 0.50),
                accent.withValues(alpha: 0.10),
                Colors.transparent,
              ],
              stops: const [0, 0.55, 1],
            ),
          ),
        ),
        // 顶部一圈提亮，模拟参考图左上角的天光
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-1.0, -1.0),
              radius: 1.1,
              colors: [glow.withValues(alpha: 0.26), Colors.transparent],
            ),
          ),
        ),
        // 暗化：压住模糊封面，保证白字对比度
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.black.withValues(alpha: 0.20),
                Colors.black.withValues(alpha: 0.50),
                Colors.black.withValues(alpha: 0.66),
              ],
              stops: const [0, 0.55, 1],
            ),
          ),
        ),
      ],
    );
  }

  /// 车机皮肤切换：只列车机端这套版式用得上的三款。
  void _skinSheet(BuildContext context) {
    final player = context.read<PlayerService>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF12131A),
      constraints: const BoxConstraints(maxWidth: 520),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 18, 22, 6),
              child: Text(
                '播放页皮肤',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final item in const [
              ('carplay', 'CarPlay（默认）', '苹果 CarPlay 版式 · 点封面看歌词 · 上下滑切歌'),
              ('car', '栖音Car专属', '封面自动取色 · 左文字控制 + 右方封面'),
              ('clear', '澄光', '暖橙到深蓝的柔光渐变，左封面 + 右歌词'),
              ('apple', 'Apple Music', '暗色模糊封面 + 左封面 + 右歌词'),
            ])
              ListTile(
                title: Text(
                  item.$2,
                  style: const TextStyle(color: Colors.white, fontSize: 14.5),
                ),
                subtitle: Text(
                  item.$3,
                  style: const TextStyle(color: Colors.white38, fontSize: 11.5),
                ),
                trailing: player.skin == item.$1
                    ? const Icon(
                        Icons.check_rounded,
                        color: Color(0xFF31C27C),
                        size: 20,
                      )
                    : null,
                onTap: () {
                  player.setSkin(item.$1);
                  Navigator.of(sheetContext).pop();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _ambient(MusicTrack? track, {bool clear = false}) {
    final cover = track?.cover;
    if (clear) {
      // 与手机 / 平板「澄光」同一套取色逻辑：封面主色 → 暖端 / 中间 / 冷端。
      final ramp = CoverPalette.clearRamp(_accent);
      final warm = ramp[0];
      final mid = ramp[1];
      final cool = ramp[2];
      final warmGlow = Color.lerp(warm, Colors.white, 0.40)!;
      final coolGlow = Color.lerp(cool, Colors.white, 0.32)!;
      return Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [warm, mid, cool],
                stops: const [0, 0.40, 1],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.9, -1.0),
                radius: 1.15,
                colors: [warmGlow.withValues(alpha: 0.38), Colors.transparent],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(1.0, 1.0),
                radius: 1.2,
                colors: [coolGlow.withValues(alpha: 0.24), Colors.transparent],
              ),
            ),
          ),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: TvPalette.bgBottom),
        if (cover != null && cover.isNotEmpty)
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 42, sigmaY: 42),
            child: Image.network(
              cover,
              fit: BoxFit.cover,
              cacheWidth: 420,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x8C050B16), Color(0xE6050B16)],
            ),
          ),
        ),
      ],
    );
  }

  Widget _topBar(BuildContext context, MusicTrack? track, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 20, 4),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            iconSize: 32,
            splashRadius: 30,
            color: scheme.onSurface,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              track?.title ?? '正在播放',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          // 苹果 CarPlay 车载播放页（整屏取色 + 超大控制键）
          IconButton(
            onPressed: () => _skinSheet(context),
            iconSize: 26,
            splashRadius: 24,
            color: scheme.onSurface,
            tooltip: '播放页皮肤',
            icon: const Icon(Icons.palette_outlined),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CarPlayPage()),
            ),
            iconSize: 28,
            splashRadius: 26,
            color: scheme.onSurface,
            tooltip: 'CarPlay 车载模式',
            icon: const Icon(Icons.directions_car_filled_rounded),
          ),
          const SizedBox(width: 6),
          const CarDeskButton(compact: true),
          const SizedBox(width: 10),
          const CarExitButton(compact: true),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    ColorScheme scheme,
  ) {
    final size = MediaQuery.sizeOf(context);
    // 底栏改成悬浮后变矮了，封面略微放大一点，但留出余量防小屏溢出。
    final artSize = (size.height * 0.46).clamp(210.0, 380.0);

    // 底部只留一点点，剩下的交给沉浸式控制条自己排（无底栏色块）
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TrackCover(url: track.cover, size: artSize, radius: 26),
              const SizedBox(height: 14),
              // 音源标签 + 收藏：挪到封面正下方，开车时一眼看到、一指按中
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.graphic_eq_rounded,
                          size: 15,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _sourceName(track),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Builder(
                    builder: (context) {
                      final library = context.watch<LibraryStore>();
                      final liked = library.isFavorite(track);
                      return InkWell(
                        onTap: () => library.toggleFavorite(track),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: liked
                                ? const Color(
                                    0xFFE4637A,
                                  ).withValues(alpha: 0.18)
                                : Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            liked
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            size: 24,
                            color: liked
                                ? const Color(0xFFE4637A)
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                track.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                track.artist.isEmpty ? '未知歌手' : track.artist,
                maxLines: 1,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
          const SizedBox(width: 40),
          Expanded(child: _lyricsPanel(scheme, player)),
        ],
      ),
    );
  }

  Widget _lyricsPanel(ColorScheme scheme, PlayerService player) {
    final lyrics = _lyrics;
    final lines = lyrics?.lines ?? const <LyricLine>[];
    if (lines.isEmpty) {
      return Center(
        child: Text(
          '暂无歌词',
          style: TextStyle(
            fontSize: 20,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      );
    }

    final idx = lyrics!.indexAt(player.position).clamp(0, lines.length - 1);
    // 当前行上下各两行，行距拉开，扫一眼就能跟上
    final start = (idx - 2).clamp(0, lines.length - 1);
    final end = (idx + 2).clamp(0, lines.length - 1);

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = start; i <= end; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 220),
              style: TextStyle(
                fontSize: i == idx ? 27 : 19,
                height: 1.35,
                fontWeight: i == idx ? FontWeight.w800 : FontWeight.w500,
                color: i == idx
                    ? scheme.onSurface
                    : scheme.onSurfaceVariant.withValues(
                        alpha: i == idx - 1 || i == idx + 1 ? 0.55 : 0.32,
                      ),
              ),
              child: Text(
                lines[i].text.trim().isEmpty ? '· · ·' : lines[i].text.trim(),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
      ],
    );
  }
}

/// 车机常驻播放控制条：进度 + 上一首 / 播放暂停 / 下一首 / 收藏。
/// 首页底部与播放页底部共用同一份，保证手感一致。
/// 音源中文名：车机上显示「本地 / 网易云 / 酷狗…」比显示 sd/wy 直观。
String _sourceName(MusicTrack track) {
  // 备用音源会带前缀（如 huibi:wy）：先剥掉前缀再映射中文名，
  // 否则车机上会直接显示成 "huibi:wy"，看不到「网易云」。
  var s = track.source;
  final i = s.indexOf(':');
  if (i > 0) s = s.substring(i + 1);
  switch (s) {
    case 'local':
      return '本地音乐';
    case 'wy':
      return '网易云';
    case 'kg':
      return '酷狗';
    case 'kw':
      return '酷我';
    case 'tx':
      return 'QQ 音乐';
    case 'mg':
      return '咪咕';
    case 'cloudmusic':
      return '云盘';
    case 'apple':
      return 'Apple Music';
    case 'qs':
    case 'sd':
    case 'sd2':
    case 'sd3':
      return '汽水';
    case 'bilibili':
      return '哔哩哔哩';
    default:
      return '在线音源';
  }
}

class CarControlBar extends StatelessWidget {
  const CarControlBar({super.key, this.onExpand, this.tint});

  /// 非空时右侧显示「展开」箭头，点进大播放页。
  final VoidCallback? onExpand;

  /// 底栏跟随封面取色：非空时整条底栏由这个主色推出深浅两档。
  final Color? tint;

  /// 底栏底色：把封面主色压到很低的明度，既看得出版式又压得住白字。
  static Color barColor(Color seed) {
    final hsl = HSLColor.fromColor(seed);
    return hsl
        .withLightness(0.15)
        .withSaturation(math.max(hsl.saturation, 0.32))
        .toColor();
  }

  /// 控件色：底栏本身很暗，进度条与播放键要提亮才跳得出来。
  static Color controlColor(Color seed) {
    final hsl = HSLColor.fromColor(seed);
    return hsl
        .withLightness(0.66)
        .withSaturation(math.max(hsl.saturation, 0.55))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final scheme = Theme.of(context).colorScheme;
    final track = player.current;
    final total = player.duration.inMilliseconds;
    final pos = player.position.inMilliseconds.clamp(0, total).toDouble();
    final liked = track != null && library.isFavorite(track);
    // 澄光 / Apple Music 皮肤下底栏跟着封面变色，其它情况保持原来的深蓝。
    final seed = tint;
    final accent = seed == null ? scheme.primary : controlColor(seed);
    final barBg = seed == null
        ? const Color(0xFF081426).withValues(alpha: 0.92)
        : barColor(seed).withValues(alpha: 0.94);

    return Container(
      padding: const EdgeInsets.fromLTRB(24, 8, 20, 12),
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          top: BorderSide(
            color: seed == null
                ? scheme.outlineVariant.withValues(alpha: 0.18)
                : Colors.white.withValues(alpha: 0.10),
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: accent,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.10),
              thumbColor: accent,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            ),
            child: Slider(
              value: total <= 0 ? 0 : pos.toDouble(),
              max: total <= 0 ? 1 : total.toDouble(),
              onChanged: total <= 0
                  ? null
                  : (v) => player.seek(Duration(milliseconds: v.round())),
            ),
          ),
          Row(
            children: [
              if (track != null)
                TrackCover(url: track.cover, size: 58, radius: 12),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      track?.title ?? '还没有播放歌曲',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      track == null
                          ? '选一首开始'
                          : '${track.artist.isEmpty ? '未知歌手' : track.artist} · ${_fmt(player.position)} / ${_fmt(player.duration)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              _BarButton(
                icon: Icons.skip_previous_rounded,
                size: 40,
                onTap: track == null ? null : () => player.previous(),
              ),
              const SizedBox(width: 6),
              _PlayButton(
                playing: player.isPlaying,
                onTap: player.toggle,
                color: accent,
              ),
              const SizedBox(width: 6),
              _BarButton(
                icon: Icons.skip_next_rounded,
                size: 40,
                onTap: track == null ? null : () => player.next(),
              ),
              const SizedBox(width: 14),
              _BarButton(
                icon: liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                size: 32,
                color: liked ? const Color(0xFFE4637A) : null,
                onTap: track == null
                    ? null
                    : () => library.toggleFavorite(track),
              ),
              if (onExpand != null) ...[
                const SizedBox(width: 10),
                _BarButton(
                  icon: Icons.keyboard_arrow_up_rounded,
                  size: 32,
                  onTap: onExpand,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.icon,
    required this.size,
    this.onTap,
    this.color,
  });

  final IconData icon;
  final double size;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      onPressed: onTap,
      iconSize: size,
      splashRadius: 34,
      color: color ?? scheme.onSurface.withValues(alpha: 0.85),
      disabledColor: scheme.onSurface.withValues(alpha: 0.25),
      icon: Icon(icon),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.playing,
    required this.onTap,
    this.color,
  });

  final bool playing;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fill = color ?? scheme.primary;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: fill,
          boxShadow: [
            BoxShadow(
              color: fill.withValues(alpha: 0.35),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          size: 40,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// 栖音Car专属皮肤：左侧「标题 / 歌手 / 专辑 + 控制 + 进度」，右侧方封面。
///
/// 版式对齐参考图：内容整列居中、控制键纯白无底色、进度条横跨左列，
/// 底部只剩星标与更多；背景由封面模糊 + 主色光晕自动取色。
class _QiyinCarSkin extends StatefulWidget {
  const _QiyinCarSkin({required this.track, required this.onPickSkin});

  final MusicTrack track;
  final VoidCallback onPickSkin;

  @override
  State<_QiyinCarSkin> createState() => _QiyinCarSkinState();
}

class _QiyinCarSkinState extends State<_QiyinCarSkin> {
  /// 拖动中的秒数；松手 seek 后清空，回到真实进度。
  double? _dragSeconds;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final track = widget.track;
    final liked = library.isFavorite(track);

    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        // 竖屏车机（中控竖屏 / 后装大屏）：原来的左右分栏会把封面挤成一条，
        // 改成「全屏封面 + 底部信息层」的沉浸式版式（参照手机播放页）。
        if (box.maxWidth < box.maxHeight * 0.92) {
          return _portrait(context, player, library, track, liked, box);
        }
        final artSize = (h * 0.60).clamp(160.0, 430.0);
        final titleSize = (h * 0.056).clamp(22.0, 42.0);
        final subSize = (h * 0.030).clamp(14.0, 24.0);
        final gap = (h * 0.042).clamp(12.0, 32.0);

        final duration = player.duration.inMilliseconds > 0
            ? player.duration
            : (track.duration ?? Duration.zero);
        final maxSeconds =
            duration.inMilliseconds <= 0 ? 1.0 : duration.inMilliseconds / 1000;
        final posSeconds = (_dragSeconds ??
                player.position.inMilliseconds / 1000.0)
            .clamp(0.0, maxSeconds)
            .toDouble();
        final remain = (maxSeconds - posSeconds).clamp(0.0, maxSeconds);

        return Stack(
          children: [
            Positioned(
              left: 16,
              top: 8,
              child: _circle(
                Icons.arrow_back_ios_new_rounded,
                () => Navigator.of(context).maybePop(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(46, 20, 38, 22),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          track.title,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: titleSize,
                            height: 1.16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(height: gap * 0.42),
                        Text(
                          track.artist.isEmpty ? '未知歌手' : track.artist,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: subSize,
                            fontWeight: FontWeight.w500,
                            color: Colors.white.withValues(alpha: 0.76),
                          ),
                        ),
                        if (track.album.isNotEmpty) ...[
                          SizedBox(height: gap * 0.18),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  track.album,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: subSize * 0.82,
                                    color: Colors.white.withValues(alpha: 0.52),
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: subSize * 0.95,
                                color: Colors.white.withValues(alpha: 0.42),
                              ),
                            ],
                          ),
                        ],
                        SizedBox(height: gap),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _ctrl(
                              Icons.skip_previous_rounded,
                              subSize * 1.55,
                              () => player.previous(),
                            ),
                            SizedBox(width: gap * 1.15),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: player.toggle,
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: gap * 0.18,
                                  vertical: 2,
                                ),
                                child: Icon(
                                  player.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: titleSize * 1.42,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            SizedBox(width: gap * 1.15),
                            _ctrl(
                              Icons.skip_next_rounded,
                              subSize * 1.55,
                              () => player.next(),
                            ),
                          ],
                        ),
                        SizedBox(height: gap * 0.7),
                        Row(
                          children: [
                            _time(_fmtSeconds(posSeconds)),
                            Expanded(
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  activeTrackColor: Colors.white,
                                  inactiveTrackColor: Colors.white.withValues(
                                    alpha: 0.26,
                                  ),
                                  thumbColor: Colors.white,
                                  overlayColor: Colors.white.withValues(
                                    alpha: 0.12,
                                  ),
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 6.5,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 14,
                                  ),
                                ),
                                child: Slider(
                                  value: posSeconds,
                                  max: maxSeconds,
                                  onChanged: duration.inMilliseconds <= 0
                                      ? null
                                      : (v) =>
                                          setState(() => _dragSeconds = v),
                                  onChangeEnd: duration.inMilliseconds <= 0
                                      ? null
                                      : (v) {
                                          player.seek(
                                            Duration(
                                              milliseconds: (v * 1000).round(),
                                            ),
                                          );
                                          setState(() => _dragSeconds = null);
                                        },
                                ),
                              ),
                            ),
                            _time('-${_fmtSeconds(remain)}'),
                          ],
                        ),
                        SizedBox(height: gap * 0.42),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _ctrl(
                              liked
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              subSize * 1.3,
                              () => library.toggleFavorite(track),
                              color: liked
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.72),
                            ),
                            SizedBox(width: gap * 1.0),
                            _ctrl(
                              Icons.more_horiz_rounded,
                              subSize * 1.3,
                              widget.onPickSkin,
                              color: Colors.white.withValues(alpha: 0.72),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: 40),
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.42),
                          blurRadius: 30,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: TrackCover(
                      url: track.cover,
                      size: artSize,
                      radius: 14,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 竖屏沉浸式：整屏封面 + 底部渐变压暗的信息层。
  ///
  /// 版式对齐手机播放页：左标题/歌手，右侧收藏 + 更多，细进度条，
  /// 一行「当前时间 · 音源 · 总时长」，底部三键。
  Widget _portrait(
    BuildContext context,
    PlayerService player,
    LibraryStore library,
    MusicTrack track,
    bool liked,
    BoxConstraints box,
  ) {
    final w = box.maxWidth;
    final h = box.maxHeight;
    final short = w < 380;
    final titleSize = (w * (short ? 0.082 : 0.072)).clamp(22.0, 36.0);
    final subSize = (w * 0.038).clamp(12.0, 16.0);
    final circleSize = (w * 0.135).clamp(38.0, 52.0);

    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds =
        duration.inMilliseconds <= 0 ? 1.0 : duration.inMilliseconds / 1000;
    final posSeconds = (_dragSeconds ?? player.position.inMilliseconds / 1000.0)
        .clamp(0.0, maxSeconds)
        .toDouble();

    Widget circle(IconData icon, bool filled, VoidCallback? onTap) {
      return GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: circleSize,
          height: circleSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: filled ? 0.22 : 0.12),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 1,
            ),
          ),
          child: Icon(
            icon,
            size: circleSize * 0.46,
            color: Colors.white.withValues(alpha: 0.92),
          ),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 封面铺满整屏（cover 裁切），比左右分栏更有沉浸感
        Positioned.fill(
          child: TrackCover(
            url: track.cover,
            size: (w > h ? w : h) * 1.16,
            radius: 0,
          ),
        ),
        // 底部渐变压暗：保证文字在亮色封面上也读得清
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.34),
                  Colors.black.withValues(alpha: 0.12),
                  Colors.black.withValues(alpha: 0.62),
                  const Color(0xF00B0B10),
                ],
                stops: const [0.0, 0.34, 0.62, 1.0],
              ),
            ),
          ),
        ),
        Positioned(
          left: 12,
          top: 10,
          child: _circle(Icons.arrow_back_ios_new_rounded, () {
            Navigator.of(context).maybePop();
          }),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              short ? 18 : 24,
              0,
              short ? 18 : 24,
              18,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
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
                              fontSize: titleSize,
                              height: 1.14,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            track.artist.isEmpty
                                ? (track.album.isEmpty
                                      ? '未知歌手'
                                      : track.album)
                                : (track.album.isEmpty
                                      ? track.artist
                                      : '${track.artist} · ${track.album}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: subSize,
                              color: Colors.white.withValues(alpha: 0.66),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    circle(
                      liked ? Icons.star_rounded : Icons.star_border_rounded,
                      liked,
                      () => library.toggleFavorite(track),
                    ),
                    const SizedBox(width: 10),
                    circle(
                      Icons.more_horiz_rounded,
                      false,
                      widget.onPickSkin,
                    ),
                  ],
                ),
                SizedBox(height: short ? 18 : 24),
                // 细进度条：拖动时只更新本地值，松手才 seek
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: Colors.white.withValues(alpha: 0.28),
                    thumbColor: Colors.white,
                    overlayColor: Colors.white.withValues(alpha: 0.12),
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5.5,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 13,
                    ),
                  ),
                  child: Slider(
                    value: posSeconds,
                    max: maxSeconds,
                    onChanged: duration.inMilliseconds <= 0
                        ? null
                        : (v) => setState(() => _dragSeconds = v),
                    onChangeEnd: duration.inMilliseconds <= 0
                        ? null
                        : (v) {
                            player.seek(
                              Duration(milliseconds: (v * 1000).round()),
                            );
                            setState(() => _dragSeconds = null);
                          },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      _time(_fmtSeconds(posSeconds)),
                      const Spacer(),
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: subSize * 0.95,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _sourceName(track),
                        style: TextStyle(
                          fontSize: subSize * 0.92,
                          color: Colors.white.withValues(alpha: 0.72),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      _time(_fmtSeconds(maxSeconds)),
                    ],
                  ),
                ),
                SizedBox(height: short ? 12 : 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _ctrl(
                      Icons.skip_previous_rounded,
                      (w * 0.115).clamp(30.0, 44.0),
                      () => player.previous(),
                    ),
                    SizedBox(width: (w * 0.14).clamp(40.0, 72.0)),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: player.toggle,
                      child: Icon(
                        player.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: (w * 0.16).clamp(44.0, 64.0),
                        color: Colors.white,
                      ),
                    ),
                    SizedBox(width: (w * 0.14).clamp(40.0, 72.0)),
                    _ctrl(
                      Icons.skip_next_rounded,
                      (w * 0.115).clamp(30.0, 44.0),
                      () => player.next(),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _circle(IconData icon, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.26),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: Icon(icon, size: 20, color: Colors.white),
      ),
    );
  }

  Widget _ctrl(
    IconData icon,
    double size,
    VoidCallback? onTap, {
    Color color = Colors.white,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Icon(icon, size: size, color: color),
      ),
    );
  }

  String _fmtSeconds(double seconds) =>
      CarControlBar._fmt(Duration(seconds: seconds.round()));

  Widget _time(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: Colors.white.withValues(alpha: 0.68),
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// 沉浸式控制条：透明底、直接浮在取色背景上（参考 CarPlay 版式）。
///
/// 结构：细进度条 → 当前时间 / 剩余时间 → 循环·随机·收藏·队列。
/// 没有独立底栏色块，封面和歌词可以一直排到屏幕底边。
class _ImmersiveBar extends StatefulWidget {
  const _ImmersiveBar({required this.accent, required this.onQueue});

  final Color accent;
  final VoidCallback onQueue;

  @override
  State<_ImmersiveBar> createState() => _ImmersiveBarState();
}

class _ImmersiveBarState extends State<_ImmersiveBar> {
  double? _dragSeconds;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final track = player.current;
    if (track == null) return const SizedBox.shrink();

    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds =
        duration.inMilliseconds <= 0 ? 1.0 : duration.inMilliseconds / 1000;
    final posSeconds =
        (_dragSeconds ?? player.position.inMilliseconds / 1000.0)
            .clamp(0.0, maxSeconds)
            .toDouble();
    final remain = (maxSeconds - posSeconds).clamp(0.0, maxSeconds);
    final liked = library.isFavorite(track);

    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 0, 26, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 26,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: Colors.white.withValues(alpha: 0.92),
                inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                thumbColor: Colors.white,
                overlayColor: Colors.white.withValues(alpha: 0.12),
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 6.5,
                ),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                value: posSeconds,
                max: maxSeconds,
                onChanged: duration.inMilliseconds <= 0
                    ? null
                    : (v) => setState(() => _dragSeconds = v),
                onChangeEnd: duration.inMilliseconds <= 0
                    ? null
                    : (v) {
                        player.seek(
                          Duration(milliseconds: (v * 1000).round()),
                        );
                        setState(() => _dragSeconds = null);
                      },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                _time(_fmtSeconds(posSeconds)),
                const Spacer(),
                _time('-${_fmtSeconds(remain)}'),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _tool(
                player.repeat
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                active: player.repeat,
                onTap: player.toggleRepeat,
              ),
              _tool(
                Icons.shuffle_rounded,
                active: player.shuffle,
                onTap: player.toggleShuffle,
              ),
              _tool(
                liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                active: liked,
                activeColor: const Color(0xFFFF5A6E),
                onTap: () => library.toggleFavorite(track),
              ),
              _tool(Icons.queue_music_rounded, onTap: widget.onQueue),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tool(
    IconData icon, {
    bool active = false,
    Color? activeColor,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 6),
        child: Icon(
          icon,
          size: 25,
          color: active
              ? (activeColor ?? Colors.white)
              : Colors.white.withValues(alpha: 0.60),
        ),
      ),
    );
  }

  String _fmtSeconds(double seconds) {
    final d = Duration(seconds: seconds.round());
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _time(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        color: Colors.white.withValues(alpha: 0.82),
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
