import '../models/music_track.dart';

enum PluginStatus { idle, loading, ready, error }

/// 统一的插件抽象：LX 音源与 MusicFree 插件都实现它。
abstract class MusicPlugin {
  String get id;

  String get displayName;

  /// 插件版本 / 作者等描述。
  String get description;

  PluginStatus get status;

  String get statusMessage;

  /// 该插件可用的音源。
  List<PluginSource> get sources;

  Future<void> initialize();

  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  });

  /// 解析播放地址；[quality] 为插件声明的音质 key（如 320k / flac）。
  Future<String?> resolveUrl(MusicTrack track, String quality);

  Future<String?> lyric(MusicTrack track);

  Future<void> dispose();
}

class PluginException implements Exception {
  PluginException(this.message);

  final String message;

  @override
  String toString() => message;
}
