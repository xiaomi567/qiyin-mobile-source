import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/secret.dart';
import '../../models/music_track.dart';
import '../../services/player_service.dart';
import '../../services/qishui_car.dart';
import 'player_page.dart';
import 'qishui_library_page.dart'
    show qishuiQualityKey, qishuiQualityLabel;

/// 多平台直连搜索：走 music-lib 网关（/api/ml/search + /api/ml/url），
/// 搜到即取直链，点击直接用外链播放（不经插件、不跨源）。
class MultiSearchPage extends StatefulWidget {
  const MultiSearchPage({super.key, required this.platform, required this.name});

  final String platform;
  final String name;

  @override
  State<MultiSearchPage> createState() => _MultiSearchPageState();
}

class _MultiSearchPageState extends State<MultiSearchPage> {
  static String get _base => 'https://${Secret.gatewayHost}';
  static String get _share => Secret.shareCode;

  final _kw = TextEditingController();
  // 取流链路必须快失败：连接 6s、整包 10s。以前 30s 的接收超时会让
  // 某一个平台（如 QQ）网关无响应时一直干等，用户体感就是「点了没反应」。
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 6),
    receiveTimeout: const Duration(seconds: 10),
  ));

  List<Map<String, dynamic>> _songs = [];
  bool _loading = false;
  String? _err;
  String? _playingId;

  @override
  void dispose() {
    _kw.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final kw = _kw.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _loading = true;
      _err = null;
      _songs = [];
    });
    try {
      // 汽水车机协议：走自家网关（抖音扫码登录后可用）
      if (widget.platform == 'qishui_car') {
        final list = await QishuiCar.instance.search(kw, limit: 20);
        if (!mounted) return;
        setState(() => _songs = list
            .map((s) => <String, dynamic>{
                  'id': s.id,
                  'name': s.name,
                  'artist': s.artist,
                  'album': s.album,
                  'cover': s.cover,
                  'duration': (s.durationMs / 1000).round(),
                })
            .toList());
        if (list.isEmpty) setState(() => _err = '没有搜到歌曲（可先到汽水账号页扫码登录）');
        return;
      }
      final r = await _dio.get('$_base/api/ml/search', queryParameters: {
        'p': widget.platform,
        'kw': kw,
        'limit': 20,
        'sharecode': _share,
      });
      final m = r.data is Map ? r.data as Map : const {};
      if (m['ok'] == true) {
        setState(() => _songs = (m['songs'] as List)
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList());
      } else {
        setState(() => _err = '${m['msg'] ?? '搜索失败'}');
      }
    } catch (e) {
      if (mounted) setState(() => _err = '网络异常：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _play(Map<String, dynamic> s) async {
    final id = '${s['id'] ?? ''}';
    if (id.isEmpty) return;
    // 记住歌曲选择：点击的已是当前播放曲目，不重新开始
    final player = context.read<PlayerService>();
    // 点的是当前这首、而且它正在正常播 / 正在取流：不重来。
    // 但如果这首歌刚刚播失败了（error 还挂着）或已经停下，就照常重走一遍
    // 取流——否则「失败后再次点击」会被这里直接 return 掉，看着就是
    // 「点了完全没反应」，只能去重启或换一首。
    if (player.current?.uid == '${widget.platform}:$id' &&
        player.error == null &&
        (player.isPlaying || player.isLoading)) {
      return;
    }
    setState(() => _playingId = id);
    try {
      String url = '';
      String failMsg = '';
      var qLabel = '';
      var qKey = '';
      if (widget.platform == 'qishui_car') {
        final info = await QishuiCar.instance.audioInfo(id);
        if (info.url == null) {
          failMsg = '取流失败（未登录或该曲无未加密音源）';
        } else {
          url = info.url!;
          qLabel = qishuiQualityLabel(info.quality);
          qKey = qishuiQualityKey(info.quality);
        }
      } else {
        final r = await _dio.get('$_base/api/ml/url', queryParameters: {
          'p': widget.platform,
          'id': id,
          'sharecode': _share,
        });
        final m = r.data is Map ? r.data as Map : const {};
        url = '${m['url'] ?? ''}';
        if (url.isEmpty) failMsg = '${m['msg'] ?? '无直链'}';
        // 网关取不到直链（服务波动 / 接口限流）时，回退到已开启的音源插件
        // 现场解析一次 —— 否则「开启音源插件后搜索酷狗 / QQ / 网易云」
        // 会因为网关单点失败而全部放不了。
        if (url.isEmpty) {
          try {
            final fallback = MusicTrack(
              id: id,
              source: widget.platform,
              title: '${s['name'] ?? ''}',
              artist: '${s['artist'] ?? ''}',
              album: '${s['album'] ?? ''}',
              cover: '${s['cover'] ?? ''}'.isEmpty ? null : '${s['cover']}',
            );
            final u = await player.plugins
                .resolveUrl(fallback, player.quality)
                // 插件回退也要快失败：6s 内拿不到就判这一首失败。
                // 拖太久会占住 JS 沙箱队列，影响其他音源的点播。
                .timeout(const Duration(seconds: 6), onTimeout: () => '');
            if (u.isNotEmpty) {
              url = u;
              failMsg = '';
            }
          } catch (_) {}
        }
      }
      if (url.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('取流失败：$failMsg')),
        );
        return;
      }
      final dur = (s['duration'] is num) ? (s['duration'] as num).toInt() : 0;
      final track = MusicTrack(
        id: id,
        source: widget.platform,
        title: '${s['name'] ?? ''}',
        artist: '${s['artist'] ?? ''}',
        album: '${s['album'] ?? ''}',
        cover: '${s['cover'] ?? ''}'.isEmpty ? null : '${s['cover']}',
        duration: dur > 0 ? Duration(seconds: dur) : null,
        extra: {
          'directUrl': url,
          if (qKey.isNotEmpty) 'quality': qKey,
          // 搜索直连曲：这条直链是刚才现场取到的，失败就该只报这一首。
          // 绝不能再进插件换源 / 跨平台兜底（那会长时间占住 JS 沙箱队列，
          // 把后面点的汽水 / 酷狗 / 网易云一并拖成「一直转圈」）。
          'directOnly': true,
        },
      );
      if (!mounted) return;
      await context.read<PlayerService>().playTrack(track);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(qLabel.isEmpty
              ? '正在播放：${track.title}'
              : '正在播放：${track.title} · $qLabel'),
        ),
      );
      // 跳转到播放页
      await Navigator.of(context).push(phonePlayerRoute<void>());
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('播放失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _playingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF0F1712) : const Color(0xFFFAFAFA);
    final text = dark ? Colors.white : const Color(0xFF1C1C1E);
    final sub = dark ? Colors.white60 : const Color(0xFF8A8A90);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: Text('${widget.name} · 直连搜索'),
        backgroundColor: bg,
        elevation: 0,
        foregroundColor: text,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _kw,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _search(),
                      style: TextStyle(color: text, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: '输入歌名 / 歌手',
                        hintStyle: TextStyle(color: sub, fontSize: 13),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 11),
                        filled: true,
                        fillColor: dark ? const Color(0xFF1A211C) : Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 42,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _search,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF3482FF),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(_loading ? '…' : '搜索',
                          style: const TextStyle(fontSize: 13.5)),
                    ),
                  ),
                ],
              ),
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(_err!,
                    style: const TextStyle(
                        color: Color(0xFFFF453A), fontSize: 12.5)),
              ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 20),
                itemCount: _songs.length,
                separatorBuilder: (_, __) => Divider(
                    height: 1, color: sub.withValues(alpha: 0.12)),
                itemBuilder: (ctx, i) {
                  final s = _songs[i];
                  final id = '${s['id'] ?? ''}';
                  final isCurrent =
                      player.current?.uid == '${widget.platform}:$id';
                  return ListTile(
                    dense: true,
                    onTap: () => _play(s),
                    leading: Icon(
                      _playingId == id
                          ? Icons.hourglass_top_rounded
                          : (isCurrent
                              ? Icons.graphic_eq_rounded
                              : Icons.play_circle_outline_rounded),
                      color: isCurrent
                          ? const Color(0xFF34C759)
                          : const Color(0xFF3482FF),
                      size: 26,
                    ),
                    title: Text('${s['name'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: text, fontSize: 14)),
                    subtitle: Text('${s['artist'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: sub, fontSize: 11.5)),
                    trailing: Text(
                      (s['ext'] ?? '').toString().toUpperCase(),
                      style: TextStyle(color: sub, fontSize: 10.5),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
