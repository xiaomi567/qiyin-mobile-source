import 'dart:async';

import '../models/music_track.dart';
import 'lyric_overlay.dart';
import 'lyric_service.dart';
import 'media_service.dart';
import 'player_service.dart';

/// 状态栏歌词推送器。
///
/// 为什么需要它：`LyricOverlay.update()` 以前只有播放页在用，播放页一关、
/// 或者用户从「歌词设置 → 状态栏歌词」直接打开悬浮窗，就再也没人往里推歌词，
/// 悬浮窗永远停在那句「状态栏歌词已开启」——表现就是「打开了但歌词不显示」。
///
/// 这里做成全局单例：只要播放器在放歌，就按播放进度算出当前行，
/// 同时喂给悬浮窗和媒体通知，与界面上有没有播放页无关。
class LyricTicker {
  LyricTicker._();

  static final LyricTicker instance = LyricTicker._();

  PlayerService? _player;
  Future<Lyrics?> Function(MusicTrack)? _loader;
  Timer? _timer;

  String _uid = '';
  Lyrics? _lyrics;
  /// 折叠了音译 / 译文行之后的展示用歌词，索引与推送保持一致。
  Lyrics? _shown;
  bool _loading = false;
  int _lastIndex = -1;
  String _lastText = '';
  int _retryAt = 0;

  /// 绑定播放器与歌词加载器（由 shell 启动时调用，重复调用幂等）。
  void attach(
    PlayerService player,
    Future<Lyrics?> Function(MusicTrack) loader,
  ) {
    _player = player;
    _loader = loader;
    // 300ms 一跳：比整秒刷新更跟手，开销只有一次数组二分。
    _timer ??= Timer.periodic(
      const Duration(milliseconds: 300),
      (_) => _tick(),
    );
  }

  /// 悬浮窗开着，或者通知栏歌词开着，才需要逐行推送。
  bool get _wanted =>
      LyricOverlay.instance.enabled.value || MediaService.lyricStatusBar;

  Future<void> _tick() async {
    final player = _player;
    if (player == null) return;
    final track = player.current;
    if (track == null) {
      if (_uid.isNotEmpty) {
        _uid = '';
        _lyrics = null;
        _shown = null;
        _lastIndex = -1;
        _push('');
      }
      return;
    }
    // 换歌：重置（1.51：渐变歌词随切歌自动切换到新配色）
    if (track.uid != _uid) {
      LyricOverlay.instance.onTrackChanged();
      _uid = track.uid;
      _lyrics = null;
      _shown = null;
      _lastIndex = -1;
      _lastText = '';
      _retryAt = 0;
    }
    if (!_wanted) return;
    final lyrics = _lyrics;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (lyrics == null) {
      // 需要显示时才拉歌词；失败 / 空结果 10 秒后再试一次
      if (!_loading && now >= _retryAt) _load(track);
      if (LyricOverlay.instance.enabled.value) {
        _push(_loading ? '歌词加载中…' : '暂无歌词');
      }
      return;
    }
    if (lyrics.isEmpty) {
      if (LyricOverlay.instance.enabled.value) _push('纯音乐');
      return;
    }
    final shown = _shown ?? lyrics;
    final index = shown.indexAt(player.position);
    if (index == _lastIndex) return;
    _lastIndex = index;
    final lines = shown.lines;
    final line = (index >= 0 && index < lines.length) ? lines[index] : null;
    _push(
      line?.text.trim() ?? '',
      sub: line?.roman,
      trans: line?.translation,
    );
  }

  Future<void> _load(MusicTrack track) async {
    final loader = _loader;
    if (loader == null || _loading) return;
    _loading = true;
    try {
      final lyrics = await loader(track);
      // 加载期间可能已经切歌：只有还是同一首才落盘
      if (track.uid != _uid) return;
      _lyrics = lyrics;
      _shown = (lyrics == null || lyrics.isEmpty)
          ? null
          : Lyrics(lyrics.displayLines(withTranslation: true));
      _lastIndex = -1;
      if (lyrics == null || lyrics.isEmpty) {
        _retryAt = DateTime.now().millisecondsSinceEpoch + 10000;
      }
    } catch (_) {
      _retryAt = DateTime.now().millisecondsSinceEpoch + 10000;
    } finally {
      _loading = false;
    }
  }

  void _push(String text, {String? sub, String? trans}) {
    if (text == _lastText) return;
    _lastText = text;
    if (LyricOverlay.instance.enabled.value) {
      unawaited(LyricOverlay.instance.update(text, sub: sub, trans: trans));
    }
    // 通知栏：Dart 侧只记一行，下次 sync 带上；这里主动推一帧让本行立刻生效
    MediaService.lyricLine = text;
    final player = _player;
    if (player != null) {
      try {
        MediaService.instance?.sync(player);
      } catch (_) {}
    }
  }
}
