import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/player_service.dart';
import '../pages/player_page.dart';
import 'miu_spinner.dart';
import 'track_cover.dart';

/// 播放栏：与底栏合并成一块，左右贴边、不留任何外边距。
/// 左侧封面 + 标题 / 歌手，右侧暂停 / 播放 + 下一首。
/// 向下滑动可收起。
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key});

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    // 只订阅真正影响画面的三个字段。
    //
    // 以前是 context.watch 整个 PlayerService：播放中进度每 200ms 推一次
    // notifyListeners，这块玻璃里的内容就跟着重建一次——底栏是常驻的，
    // 等于整机在息屏听歌时也在持续 layout。select 之后进度变化不再触发
    // 这里的 rebuild，只有换歌 / 播放暂停 / 加载态才会重画。
    final track = context.select((PlayerService p) => p.current);
    if (track == null) return const SizedBox.shrink();
    final playing = context.select((PlayerService p) => p.isPlaying);
    final loading = context.select((PlayerService p) => p.isLoading);
    // 固定一种形态：不再支持「下滑收成小条」，
    // 否则一不小心下滑，播放栏就变成矮条，看着像「播放栏不见了」。
    return _fullBar(track, playing, loading, colors);
  }

  Widget _fullBar(
    MusicTrack track,
    bool playing,
    bool loading,
    MiuixColors colors,
  ) {
    // 进度条已去掉：底栏是一整片玻璃，播放进度在播放页看
    return SizedBox(
      height: 60,
      child: Row(
        children: [
          const SizedBox(width: 9),
          // 封面用 Hero：点迷你条进播放页时，这枚 44 的小封面会一路放大
          // 到播放页中间的大封面（播放页 / 歌词页 / 队列页共用同一个 tag），
          // 退出时再缩回原位 —— 转场现在是淡入而不是整页上推，Hero 的
          // 起终点都在屏幕内，不会出现「先飞到屏幕外再跳回来」。
          Hero(
            tag: 'player-cover',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: TrackCover(url: track.cover, size: 44, radius: 13),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).push(playerRoute()),
              // 左右滑切歌：右滑下一首，左滑上一首
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (v > 180) {
                  context.read<PlayerService>().next(); // 右滑 → 下一首
                } else if (v < -180) {
                  context.read<PlayerService>().previous(); // 左滑 → 上一首
                }
              },
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    track.artist.isEmpty ? track.album : track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 18),
              child: SizedBox(
                width: 18,
                height: 18,
                child: Center(child: MiuSpinner(size: 18)),
              ),
            )
          else ...[
            _iconBtn(
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 30,
              color: colors.onSurface,
              onTap: context.read<PlayerService>().toggle,
            ),
            _iconBtn(
              icon: Icons.skip_next_rounded,
              size: 27,
              color: colors.onSurface,
              onTap: context.read<PlayerService>().next,
            ),
          ],
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// 播放条右侧的纯图标按钮：不带水波纹底色，命中区 40×40。
  Widget _iconBtn({
    required IconData icon,
    required double size,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 42,
        height: 60,
        child: Center(child: Icon(icon, size: size, color: color)),
      ),
    );
  }
}
